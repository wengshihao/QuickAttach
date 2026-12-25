//! A single foreground application, original sheet and immutable file version
//! for the duration of a click. All reads and effects use the same native
//! objects. The application UI can only cancel or withdraw its source grant.
use super::{
    controls,
    element::{Element, Location},
    pane::{Kind, Pane},
    route::{pause, Route},
    Context, Probe, State, Window,
};
use crate::darwin::{files, properties::Properties, scan::DiskStamp, tree::canonical};
use quick_core::{
    activation::Host,
    navigation::{self, Evidence, Operation, Outcome, Port},
    search,
};
use std::{cell::OnceCell, ffi::CStr, path::Path};

use crate::darwin::tree::Folder;
struct Candidate<'a> {
    original: &'a CStr,
    path: String,
    parent: String,
    stamp: DiskStamp,
    properties: Properties,

    route: OnceCell<Option<Route>>,
}
// Query special locations only if navigation is needed. A same-directory
// selection must not contact a volume provider or resolve unrelated paths.
fn route(parent: &str) -> Option<Route> {
    use objc2_foundation::{
        NSFileManager, NSSearchPathDirectory as Directory, NSSearchPathDomainMask as Domain,
        NSString, NSURLVolumeURLKey, NSURL,
    };
    let url = NSURL::fileURLWithPath_isDirectory(&NSString::from_str(parent), true);
    let volume = {
        let mut value = None;
        unsafe {
            let _ = url.getResourceValue_forKey_error(&mut value, NSURLVolumeURLKey);
        }
        value
            .and_then(|v| v.downcast_ref::<NSURL>()?.path())
            .map(|s| canonical(&s.to_string()).into_owned())
    };
    let file_manager = NSFileManager::defaultManager();
    let locate = |dir| {
        file_manager
            .URLsForDirectory_inDomains(dir, Domain::UserDomainMask)
            .firstObject()
            .and_then(|u| u.path())
            .map(|s| canonical(&s.to_string()).into_owned())
    };
    Route::new(
        parent,
        volume.as_deref(),
        locate(Directory::DownloadsDirectory).as_deref(),
        locate(Directory::DesktopDirectory).as_deref(),
    )
}
impl Candidate<'_> {
    fn route(&self) -> Option<&Route> {
        self.route.get_or_init(|| route(&self.parent)).as_ref()
    }
    fn unchanged(&self) -> bool {
        files::read(self.original, false) == Some(self.stamp)
    }
}

pub(super) struct Transaction<'a> {
    pub(super) context: Context<'a>,
    target: Element,
    host: Host,
    probe: &'a Probe,
    folder: &'a Folder,
    active_click: &'a dyn Fn() -> bool,
    file: Candidate<'a>,
    ready: Option<Window>,
    pub(super) prior: Option<Location>,
    found: Option<(Pane, Element)>,
    active: Option<Pane>,
}

struct Search<'a, 'b> {
    txn: &'a Transaction<'b>,
    pane: Pane,
    path: &'a str,
    name: &'a str,
    parent: &'a str,
    rows: Vec<Element>,
}
impl search::View for Search<'_, '_> {
    fn now(&self) -> f64 {
        self.txn.context.now()
    }
    fn visible(&mut self, limit: usize) -> Option<usize> {
        self.rows = self.pane.visible(limit);
        Some(self.rows.len())
    }
    fn page(&mut self, start: usize, limit: usize) -> Option<usize> {
        if !self.txn.front() {
            return None;
        }
        self.rows = self.pane.items(start, limit, false);
        Some(self.rows.len())
    }
    fn inspect(&mut self, index: usize, names: bool) -> Option<search::Evidence> {
        use search::Evidence::*;
        if !self.txn.authorized(0) {
            return None;
        }
        let row = self.rows.get(index)?;
        if names && self.pane.kind == Kind::Icons {
            let id = row.id();
            let label = canonical(&id);
            if !label.is_empty() && label != self.name {
                return Some(Unrelated);
            }
            if label == self.name && !self.pane.revealed(row) {
                return Some(OffscreenName);
            }
        }
        Some(match row.row_url() {
            Some(url) if url.parent() == Some(self.parent) => {
                if url.path == self.path {
                    Exact
                } else {
                    SameParent
                }
            }
            _ => Unrelated,
        })
    }
    fn reveal(&mut self, index: usize) -> bool {
        let Some(row) = self.rows.get(index) else {
            return false;
        };
        self.pane.scroll_to(row, || {
            self.txn.current().is_ok_and(|w| {
                w.pane.as_ref() == Some(&self.pane)
                    && self.pane.selection().is_some_and(|rows| rows.len() < 2)
            }) && self.txn.front()
        })
    }
    fn reacquire(&mut self, delay: f64) -> bool {
        pause(delay);
        let Some(pane) = self.txn.current().ok().and_then(|window| window.pane) else {
            return false;
        };
        if pane != self.pane {
            return false;
        }
        self.pane = pane;
        true
    }
}

impl Transaction<'_> {
    fn authorized(&self, kind: u8) -> bool {
        (self.active_click)()
            && (kind == 0 || self.probe.front())
            && (kind != 2 || self.folder.valid())
    }
    pub(super) fn front(&self) -> bool {
        self.authorized(1)
    }
    pub(super) fn live(&self) -> bool {
        self.authorized(2)
            && self.file.unchanged()
            && self
                .file
                .properties
                .check(self.file.original, false)
                .is_some()
    }
    fn matches(&self, url: &Location) -> bool {
        !url.directory
            && url.path == self.file.path
            && url.parent() == Some(&self.file.parent)
            && self.file.unchanged()
            && self.authorized(2)
    }
    pub(super) fn current(&self) -> Result<Window, State> {
        if !self.front() {
            return Err(State::Closed);
        }
        let window = self.context.target(false)?;
        if window.sheet != self.target || window.host != self.host {
            return Err(State::Present);
        }
        Ok(window)
    }
    pub(super) fn locate(
        &self,
        pane: &Pane,
        path: &str,
        deadline: f64,
        extended: bool,
    ) -> (Option<Element>, bool) {
        let Some((parent, name)) = path.rsplit_once('/') else {
            return (None, false);
        };
        let parent = if parent.is_empty() { "/" } else { parent };
        let mut view = Search {
            txn: self,
            pane: pane.clone(),
            path,
            name,
            parent,
            rows: vec![],
        };
        let result = search::locate(&mut view, deadline, extended);
        (
            result.row.and_then(|i| view.rows.get(i).cloned()),
            result.here,
        )
    }
    fn find(&self, pane: &Pane, deadline: f64, extended: bool) -> (Option<Element>, bool) {
        let (row, here) = self.locate(pane, &self.file.path, deadline, extended);
        (
            row.filter(|e| e.row_url().is_some_and(|url| self.matches(&url))),
            here,
        )
    }
    fn expand(&self) {
        if self.host != Host::Save {
            return;
        }
        let Ok(window) = self.current() else {
            return;
        };
        if window.pane.is_some() {
            return;
        }
        let items = controls(&window.sheet);
        let mut switches = items.iter().filter(|(e, role)| {
            role == "AXDisclosureTriangle"
                && e.index("AXValue") == Some(0)
                && e.enabled()
                && e.actions().iter().any(|s| s == "AXPress")
        });
        if let Some((toggle, _)) = switches.next() {
            if switches.next().is_none() && self.front() && window.contains(toggle) {
                toggle.perform("AXPress");
            }
        }
    }
    fn prepare(&mut self) -> Evidence {
        if !self.live() {
            return Evidence::Stale;
        }
        let current = match self.current() {
            Ok(t) => t,
            Err(State::Transitioning) => return Evidence::Pending,
            Err(_) => return Evidence::Stale,
        };
        let Some(rows) = current.pane.as_ref().and_then(Pane::selection) else {
            return Evidence::Pending;
        };
        if !current.eligible(true, |_| false) {
            return Evidence::Pending;
        }
        if rows.len() > 1 {
            return Evidence::Multiple;
        }
        self.prior = rows.first().and_then(Element::row_url);
        self.ready = Some(current);
        Evidence::Ready
    }
    fn lookup(&mut self, end: f64, extended: bool) -> Evidence {
        let fresh;
        let target = if extended {
            if !self.live() {
                return Evidence::Stale;
            }
            fresh = match self.current() {
                Ok(t) => t,
                Err(State::Present | State::Closed) => return Evidence::Stale,
                Err(_) => return Evidence::Missing,
            };
            &fresh
        } else {
            let Some(first) = self.ready.as_ref() else {
                return Evidence::Stale;
            };
            first
        };
        self.found = None;
        let Some(pane) = &target.pane else {
            return Evidence::Elsewhere;
        };
        let (row, nearby) = self.find(pane, end, extended);
        if let Some(row) = row {
            self.found = Some((pane.clone(), row));
            return if pane.kind == Kind::Icons {
                Evidence::Icon
            } else {
                Evidence::Found
            };
        }
        if nearby && (extended || pane.displayed_folder().as_ref() == Some(&self.file.parent)) {
            Evidence::Here
        } else {
            Evidence::Elsewhere
        }
    }
    fn validate(&mut self, end: f64, changed: bool) -> Evidence {
        let Some((old, mut row)) = self.found.take() else {
            return Evidence::Stale;
        };
        let Some(pane) = self.current().ok().and_then(|w| w.pane) else {
            return Evidence::Stale;
        };
        if pane.kind != old.kind || !self.live() {
            return Evidence::Stale;
        }
        if (changed && pane.kind == Kind::Icons)
            || pane != old
            || !row.row_url().is_some_and(|url| self.matches(&url))
        {
            let Some(fresh) = self.find(&pane, end, true).0 else {
                return Evidence::Stale;
            };
            row = fresh;
        }
        if pane.disabled(&row, &self.file.path) {
            return Evidence::Disabled;
        }
        self.active = Some(pane.clone());
        self.found = Some((pane, row));
        Evidence::Ready
    }
    fn select(&self) -> Evidence {
        let (Some(pane), Some((_, item))) = (&self.active, &self.found) else {
            return Evidence::Stale;
        };
        if matches!(self.host, Host::Save | Host::Finder) {
            return Evidence::Stale;
        }
        if pane.select(item, || {
            self.live() && item.row_url().is_some_and(|url| self.matches(&url))
        }) {
            Evidence::Selected
        } else {
            Evidence::Denied
        }
    }
    fn readback(&self, reveal: bool) -> Evidence {
        let Some(active) = &self.active else {
            return Evidence::Stale;
        };
        if !self.live() {
            return Evidence::Stale;
        }
        let current = match self.current() {
            Ok(w) => w,
            Err(State::Transitioning) => return Evidence::Missing,
            Err(_) => return Evidence::Stale,
        };
        let Some(pane) = current.pane else {
            return Evidence::Pending;
        };
        if pane.kind != active.kind || !current.ok.is_some_and(|e| e.enabled()) {
            return Evidence::Pending;
        }
        let verify = || pane.verified(|u| self.matches(u) && self.live());
        let Some(row) = verify() else {
            return Evidence::Pending;
        };
        if pane.revealed(&row) {
            return Evidence::Visible;
        }
        if !reveal {
            return Evidence::Pending;
        }
        pane.reveal(&row, || self.front() && verify().as_ref() == Some(&row));
        Evidence::Revealing
    }
}
impl Port for Transaction<'_> {
    fn now(&mut self) -> f64 {
        self.context.now()
    }
    fn perform(&mut self, op: Operation) -> Evidence {
        use Operation::*;
        match op {
            Wait(delay) => {
                pause(delay);
                Evidence::Pending
            }
            Timeout(_) => Evidence::Pending,
            Expand => {
                self.expand();
                Evidence::Pending
            }
            Ready => self.prepare(),
            Navigate => {
                if self.live()
                    && self
                        .ready
                        .as_ref()
                        .zip(self.file.route())
                        .is_some_and(|(w, route)| route.navigate(self, w))
                {
                    Evidence::Confirmed
                } else {
                    Evidence::Stale
                }
            }
            ConfirmFolder(wait) => {
                if self
                    .file
                    .route()
                    .is_some_and(|route| route.confirmed(self, wait))
                {
                    Evidence::Confirmed
                } else {
                    Evidence::Stale
                }
            }
            Direct(end) => self.lookup(end, false),
            Search(end) => self.lookup(end, true),
            Revalidate {
                until,
                changed_folder,
            } => self.validate(until, changed_folder),
            Select => self.select(),
            Readback { allow_reveal } => self.readback(allow_reveal),
        }
    }
}

/// Retain the worker-local target. The native integration check uses the
/// exact same entry point and cannot create a transaction for a different app.
pub(super) fn choose(
    probe: &Probe,
    window: &Window,
    local: bool,
    path: &CStr,
    stamp: DiskStamp,
    folder: &Folder,
    active_click: &dyn Fn() -> bool,
) -> Outcome {
    let host = window.host;
    let target = window.sheet.clone();
    let (Ok(name), Some(properties)) = (path.to_str(), Properties::new()) else {
        return Outcome::Stale;
    };
    let file_path = canonical(name).into_owned();
    let stale = Outcome::Stale;
    let Some(parent) = Path::new(&file_path).parent().and_then(Path::to_str) else {
        return stale;
    };
    if parent != canonical(folder.path()) || !folder.valid() || !active_click() || !probe.front() {
        return stale;
    }
    let surface = match host {
        Host::Finder => return Outcome::Unsupported,
        Host::Application => navigation::Host::Open,
        Host::Save => navigation::Host::Save,
        Host::Chrome | Host::Safari => navigation::Host::Browser,
    };
    let file = Candidate {
        original: path,
        parent: parent.to_owned(),
        path: file_path,
        stamp,
        properties,
        route: OnceCell::new(),
    };
    let context = Context {
        app: &probe.app,
        owner: host,
        all: !matches!(host, Host::Safari | Host::Chrome),
    };
    let mut txn = Transaction {
        context,
        target,
        host,
        probe,
        folder,
        active_click,
        file,
        ready: None,
        prior: None,
        found: None,
        active: None,
    };
    navigation::choose(surface, local, &mut txn)
}
