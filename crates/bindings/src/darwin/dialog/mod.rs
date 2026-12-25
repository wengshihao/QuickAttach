//! macOS file dialog discovery and transactions. Native AX handles are
//! worker-local. Only the focused chain, its direct sheets and file controls
//! are inspected. There is no API for activating a confirmation button.
mod element;
pub(crate) mod monitor;
mod pane;
mod route;
mod session;
pub(super) use session::sample;
mod transaction;
#[cfg(feature = "view-check")]
mod view_check;
#[cfg(feature = "view-check")]
pub use view_check::run_view_check;

use super::{accessibility as labels, tree::canonical};
use element::{Element, Location};
use pane::Pane;
use quick_core::{
    activation::{self, Host},
    placement::Rect,
};
use std::{cell::OnceCell, ffi::c_char};

type Controls = Vec<(Element, String)>;

fn controls(sheet: &Element) -> Controls {
    let mut work = vec![sheet.clone()];
    let mut controls = vec![];
    let mut next = 0;
    while next < work.len() {
        let children = work[next].children(48);
        next += 1;
        for item in children {
            let role = item.role();
            match role.as_str() {
                "AXGroup" | "AXSplitGroup" | "AXScrollArea" | "AXUnknown" if work.len() < 70 => {
                    work.push(item)
                }
                "AXButton"
                | "AXPopUpButton"
                | "AXDisclosureTriangle"
                | "AXOutline"
                | "AXTable"
                | "AXList"
                | "AXGrid"
                | "AXBrowser"
                | "AXStaticText" => controls.push((item, role)),
                _ => (),
            }
        }
    }
    controls
}

fn append_unique(items: &mut Vec<Element>, item: Option<Element>) {
    if let Some(item) = item {
        if !items.contains(&item) {
            items.push(item);
        }
    }
}

fn sheets(window: &Element, limit: usize) -> Vec<Element> {
    let sheets = window.many("AXSheets", 0, 2);
    if sheets.is_empty() {
        window
            .children(limit)
            .into_iter()
            .filter(|e| e.role() == "AXSheet")
            .collect()
    } else {
        sheets
    }
}

#[derive(Clone)]
struct Window {
    host: Host,
    sheet: Element,
    ok: Option<Element>,
    pane: Option<Pane>,
    bounds: Rect,
    observed: f64,
    buttons: [Rect; 2],
}
impl Window {
    fn contains(&self, element: &Element) -> bool {
        if element.one("AXTopLevelUIElement").as_ref() == Some(&self.sheet) {
            return true;
        }
        let mut node = Some(element.clone());
        for _ in 0..16 {
            let Some(current) = node else {
                break;
            };
            if current == self.sheet
                || self
                    .pane
                    .as_ref()
                    .is_some_and(|pane| pane.container == current)
            {
                return true;
            }
            if current.role() == "AXWebArea" {
                return false;
            }
            node = current.one("AXParent");
        }
        false
    }
    fn eligible(&self, attached: bool, known: impl FnOnce(&Location) -> bool) -> bool {
        if !matches!(self.host, Host::Safari | Host::Chrome) {
            return true;
        }
        let enabled = self.ok.as_ref().and_then(|e| e.flag("AXEnabled"));
        if enabled != Some(true) {
            return enabled == Some(false);
        }
        let pane = self
            .pane
            .clone()
            .or_else(|| Pane::locate(&controls(&self.sheet)));
        let Some(selection) = pane.and_then(|p| p.selection()) else {
            return false;
        };
        let verified = !attached
            && selection
                .first()
                .and_then(Element::row_url)
                .as_ref()
                .is_some_and(known);
        activation::can_attach(enabled, attached, !selection.is_empty(), verified)
    }
}

#[derive(Default, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
enum State {
    #[default]
    Absent,
    Transitioning,
    Closed,
    Present,
}
struct Context<'a> {
    app: &'a Element,
    owner: Host,
    all: bool,
}
impl Context<'_> {
    fn now(&self) -> f64 {
        objc2_foundation::NSProcessInfo::processInfo().systemUptime()
    }
    fn target(&self, display: bool) -> Result<Window, State> {
        let focused = self.app.one("AXFocusedWindow");
        let window = focused.clone().or_else(|| self.app.one("AXMainWindow"));
        let mut candidates = vec![];
        if let Some(focus) = self.app.one("AXFocusedUIElement") {
            if matches!(focus.role().as_str(), "AXSheet" | "AXWindow" | "AXDialog") {
                append_unique(&mut candidates, Some(focus.clone()));
            }
            append_unique(&mut candidates, focus.one("AXTopLevelUIElement"));
            append_unique(&mut candidates, focus.one("AXWindow"));
        }
        append_unique(&mut candidates, window.clone());
        for i in 0..candidates.len() {
            let root = &candidates[i];
            if root.role() == "AXWindow"
                && !matches!(root.id().as_str(), "open-panel" | "save-panel")
            {
                for sheet in sheets(root, 24) {
                    append_unique(&mut candidates, Some(sheet));
                }
            }
        }
        if candidates.is_empty() {
            return Err(State::Transitioning);
        }
        let mut found = None;
        for candidate in &candidates {
            let Some(host) = labels::surface(&candidate.role(), &candidate.id(), Some(self.owner))
            else {
                continue;
            };
            if !self.all && host != Host::Application {
                continue;
            }
            found = Some((candidate.clone(), host));
            if host != Host::Finder {
                break;
            }
        }
        let Some((sheet, surface)) = found else {
            return Err(
                if window.is_some()
                    && !candidates
                        .iter()
                        .any(|e| e.role() == "AXSheet" || e.id() == "GoToWindow")
                {
                    State::Closed
                } else {
                    State::Absent
                },
            );
        };
        let bounds = sheet.rect().ok_or(State::Transitioning)?;
        let observed = self.now();
        if !sheet.many("AXSheets", 0, 1).is_empty()
            || candidates.iter().any(|e| e.id() == "GoToWindow")
            || sheet.children(48).iter().any(|e| e.id() == "GoToWindow")
        {
            return Err(State::Absent);
        }
        let mut target = Window {
            host: surface,
            sheet,
            ok: None,
            pane: None,
            bounds,
            observed,
            buttons: [Rect::default(); 2],
        };
        let sheet = &target.sheet;
        if surface == Host::Finder {
            if focused.as_ref() != Some(sheet)
                || candidates
                    .iter()
                    .any(|e| matches!(e.role().as_str(), "AXSheet" | "AXDialog"))
                || sheet.flag("AXMinimized") == Some(true)
            {
                return Err(State::Absent);
            }
            return Ok(target);
        }
        if self.all && display {
            target.ok = sheet.one("AXDefaultButton");
            target.buttons = [
                target
                    .ok
                    .as_ref()
                    .and_then(Element::rect)
                    .unwrap_or_default(),
                sheet
                    .one("AXCancelButton")
                    .and_then(|e| e.rect())
                    .unwrap_or_default(),
            ];
            return Ok(target);
        }
        let scan = OnceCell::new();
        let items = || scan.get_or_init(|| controls(sheet));
        let button = |attr, id: &str| {
            sheet
                .one(attr)
                .filter(|e| e.role() == "AXButton" && e.id() == id)
                .or_else(|| {
                    items()
                        .iter()
                        .find(|(e, r)| r == "AXButton" && e.id() == id)
                        .map(|(e, _)| e.clone())
                })
        };
        let ok = button("AXDefaultButton", "OKButton").ok_or(State::Transitioning)?;
        let cancel = button("AXCancelButton", "CancelButton")
            .filter(Element::enabled)
            .ok_or(State::Transitioning)?;
        if !self.all {
            let title = ok
                .text("AXTitle")
                .or_else(|| ok.text("AXDescription"))
                .unwrap_or_default();
            let title = canonical(&title);
            let prompt = self.owner == Host::Safari
                && labels::purpose(Some(self.owner), &title, true)
                && items().iter().any(|(e, r)| {
                    r == "AXStaticText"
                        && e.text("AXValue")
                            .or_else(|| e.text("AXTitle"))
                            .is_some_and(|s| labels::prompt(&s))
                });
            if !labels::purpose(Some(self.owner), &title, prompt) {
                return Err(
                    if title.is_empty() || (self.owner == Host::Safari && !prompt) {
                        State::Transitioning
                    } else {
                        State::Absent
                    },
                );
            }
            target.host = self.owner;
            if display {
                target.buttons = [
                    ok.rect().unwrap_or_default(),
                    cancel.rect().unwrap_or_default(),
                ];
            }
        }
        if !(display && target.host == Host::Chrome) {
            target.pane = Pane::locate(items());
        }
        target.ok = Some(ok);
        Ok(target)
    }
    fn focused(&self, target: &Window) -> bool {
        if let Some(focus) = self.app.one("AXFocusedUIElement") {
            return focus.id() != "PathTextField" && target.contains(&focus);
        }
        let Some(win) = self.app.one("AXFocusedWindow") else {
            return false;
        };
        if win == target.sheet {
            return true;
        }
        let attached = sheets(&win, 48);
        attached.as_slice() == std::slice::from_ref(&target.sheet)
    }
}

pub struct Probe {
    app: Element,
    pid: i32,
}
impl Probe {
    fn trusted() -> bool {
        unsafe extern "C" {
            fn AXIsProcessTrusted() -> u8;
        }
        unsafe { AXIsProcessTrusted() != 0 }
    }

    fn front(&self) -> bool {
        Self::trusted()
            && objc2_app_kit::NSWorkspace::sharedWorkspace()
                .frontmostApplication()
                .is_some_and(|app| app.processIdentifier() == self.pid)
    }

    fn owner(&self, scope: activation::Scope) -> Option<Host> {
        if scope == activation::Scope::Off || !Self::trusted() {
            return None;
        }
        // Only the view-check process observes its own synthetic open panel.
        if self.pid == std::process::id() as i32 {
            return (scope == activation::Scope::All && self.front()).then_some(Host::Application);
        }
        let front = labels::foreground(scope)?;
        if front.pid != self.pid {
            return None;
        }
        Some(front.host)
    }
}

impl Probe {
    fn new(pid: i32) -> Option<Self> {
        if pid <= 0 || !Self::trusted() {
            return None;
        }
        Some(Self {
            pid,
            app: Element::application(pid)?,
        })
    }
    fn read(&self, scope: activation::Scope, display: bool) -> Result<Window, State> {
        let owner = self.owner(scope).ok_or(State::Absent)?;
        Context {
            app: &self.app,
            owner,
            all: scope == activation::Scope::All,
        }
        .target(display)
    }
}

/// # Safety
/// The candidate is a borrowed UTF-8 directory. This diagnostic validates
/// the same route as the native chooser without interacting with a window.
#[no_mangle]
pub unsafe extern "C" fn qa_probe_route(directory: *const c_char) -> bool {
    if directory.is_null() {
        return false;
    }
    std::ffi::CStr::from_ptr(directory)
        .to_str()
        .is_ok_and(|path| route::Route::new(&canonical(path), None, None, None).is_some())
}
