//! Directory retargeting for a verified native window. Neither a menu label
//! nor a successful action is evidence that the file was selected.
use super::{
    controls,
    element::{folder_labels, Element, Location},
    pane::Kind,
    transaction::Transaction,
    State, Window,
};
use crate::darwin::{files, properties::Properties, tree::canonical};
use quick_core::{
    activation::Host,
    index::Identity,
    itinerary::{self, Destination, Directories, OptionRow, Status},
};
use std::{collections::HashMap, ffi::CString, path::Path, thread::sleep, time::Duration};

pub(super) fn pause(seconds: f64) {
    sleep(Duration::from_secs_f64(seconds));
}

fn clean(path: &str) -> bool {
    path.starts_with('/')
        && !path.chars().any(char::is_control)
        && !path.split('/').any(|s| matches!(s, "." | ".."))
        && !path.contains("//")
}

fn real(path: &str) -> bool {
    std::fs::canonicalize(path)
        .ok()
        .as_deref()
        .and_then(Path::to_str)
        .is_some_and(|resolved| {
            let actual = canonical(resolved);
            // Foundation standardizes /private/var and /private/tmp to
            // their system aliases for existing URLs. Only accept that
            // exact prefix substitution, never another symlink in the path.
            actual == path
                || (matches!(path.split('/').nth(1), Some("var" | "etc" | "tmp"))
                    && actual.strip_prefix("/private") == Some(path))
        })
}

pub(super) struct Route {
    folders: Vec<String>,
    names: HashMap<String, u64>,
    standard: Option<usize>,
}

impl Route {
    pub(super) fn new(
        destination: &str,
        volume: Option<&str>,
        downloads: Option<&str>,
        desktop: Option<&str>,
    ) -> Option<Self> {
        if destination == "/" || !clean(destination) || !real(destination) {
            return None;
        }
        let mut folders = vec![];
        for path in Path::new(destination).ancestors() {
            let path = path.to_str()?;
            if folders.len() >= 64 {
                return None;
            }
            folders.push(path.to_owned());
            if Some(path) == volume {
                break;
            }
        }
        folders.reverse();
        let mut names = HashMap::<String, u64>::new();
        let mut standard = None;
        for (i, path) in folders.iter().enumerate() {
            let mut labels = folder_labels(path, i == 0);
            if let Some(raw) = Path::new(path).file_name().and_then(|p| p.to_str()) {
                labels.push(raw.to_owned());
            }
            let system: &[&str] = if Some(path.as_str()) == downloads {
                &["下载", "下載", "Downloads"]
            } else if Some(path.as_str()) == desktop {
                &["桌面", "Desktop"]
            } else {
                &[]
            };
            if !system.is_empty() {
                standard = Some(i);
            }
            for label in labels
                .iter()
                .map(String::as_str)
                .chain(system.iter().copied())
                .filter(|s| !s.is_empty())
            {
                *names.entry(canonical(label).into_owned()).or_default() |= 1u64 << i;
            }
        }
        Some(Self {
            folders,
            names,
            standard,
        })
    }
    fn index(&self, path: &str) -> Option<usize> {
        self.folders.iter().position(|f| f == path)
    }
    fn destination(&self, origin: Option<&str>) -> Destination {
        let origin = origin.filter(|s| clean(s));
        Destination {
            count: self.folders.len(),
            current: origin.and_then(|s| self.index(s)),
            standard: self.standard,
            common: origin.and_then(|s| {
                self.folders
                    .iter()
                    .rposition(|p| Path::new(s).starts_with(p))
            }),
        }
    }
    fn label(&self, name: &str) -> u64 {
        self.names
            .get(canonical(name).as_ref())
            .copied()
            .unwrap_or(0)
    }
    fn option(&self, label: &str, url: Option<Location>) -> OptionRow {
        match url {
            None => OptionRow {
                labels: self.label(label),
                exact: -1,
            },
            Some(item) => OptionRow {
                labels: 0,
                exact: self.index(&item.path).map_or(-2, |i| i as i32),
            },
        }
    }
    fn child(&self, level: usize) -> Option<Identity> {
        let dir = self.folders.get(level.checked_add(1)?)?;
        let path = Path::new(dir);
        if path.parent() != Some(Path::new(&self.folders[level]))
            || path.file_name()?.to_str()?.starts_with('.')
            || !real(dir)
        {
            return None;
        }
        let leaf = CString::new(dir.as_str()).ok()?;
        let id = files::read(&leaf, true)?.identity;
        Properties::new()?.check(&leaf, true)?;
        Some(id)
    }
}

fn restored(item: &Location, prior: Option<&Location>, origin: Option<&str>, parent: &str) -> bool {
    if !clean(&item.path) || item.parent() != Some(parent) {
        return false;
    }
    prior.is_some_and(|p| p.path == item.path)
        || (item.directory
            && origin.is_some_and(|s| clean(s) && Path::new(s).starts_with(&item.path)))
}

fn folder_action(row: &Element, expected: &str) -> Option<(Element, String)> {
    fn opens(name: &str) -> bool {
        matches!(
            name.to_lowercase().as_str(),
            "open finder item"
                | "打开“访达”项目"
                | "打开访达项目"
                | "打開 finder 項目"
                | "打開「finder」項目"
        )
    }
    for cell in row.children(3) {
        for part in cell.children(5).into_iter().chain([cell]) {
            if !part
                .url()
                .is_some_and(|u| u.directory && u.path == expected)
            {
                continue;
            }
            for action in part.actions() {
                if matches!(
                    action.as_str(),
                    "AXOpen" | "AXOpenFinderItem" | "AXOpenItem"
                ) || opens(&action)
                    || part.description(&action).is_some_and(|title| opens(&title))
                {
                    return Some((part, action));
                }
            }
        }
    }
    None
}

struct Walker<'a, 'b> {
    txn: &'a Transaction<'b>,
    window: &'a Window,
    route: &'a Route,
    origin: Option<String>,
    expected: Option<Identity>,
}

impl Walker<'_, '_> {
    fn active(&self) -> bool {
        self.txn.front()
            && self
                .txn
                .current()
                .is_ok_and(|w| w.pane.is_some() && self.txn.context.focused(&w))
            && self.txn.front()
    }
    fn recent(&self, menu: &Element, button: &Element, minimum: usize) -> Option<usize> {
        let items: Vec<_> = menu
            .children(64)
            .into_iter()
            .filter(|e| {
                e.role() == "AXMenuItem" && e.id() == "retargetFromMenuItem:" && e.enabled()
            })
            .collect();
        let choices: Vec<_> = items
            .iter()
            .map(|e| {
                self.route
                    .option(&e.text("AXTitle").unwrap_or_default(), e.url())
            })
            .collect();
        let (row, level) = itinerary::anchor(&choices, self.route.folders.len())?;
        let item = &items[row];
        if level < minimum
            || !item.actions().iter().any(|s| s == "AXPress")
            || !button.children(48).contains(menu)
            || !menu.children(64).contains(item)
            || item.id() != "retargetFromMenuItem:"
            || !self.txn.front()
        {
            return None;
        }
        item.perform("AXPress").possible().then_some(level)
    }
    fn sidebar_row(&self, row: &Element) -> OptionRow {
        let mut nodes = vec![row.clone()];
        let mut option = OptionRow {
            labels: 0,
            exact: -1,
        };
        for depth in 0..=3 {
            let mut children = vec![];
            for part in nodes {
                if let Some(level) = part.url().and_then(|u| self.route.index(&u.path)) {
                    option.exact = level as i32;
                }
                for key in ["AXValue", "AXTitle", "AXDescription"] {
                    if let Some(labels) = part
                        .text(key)
                        .map(|s| self.route.label(&s))
                        .filter(|&n| n != 0)
                    {
                        option.labels = labels;
                        break;
                    }
                }
                if depth < 3 && children.len() < 12 {
                    children.extend(part.children(6));
                }
            }
            if option.exact >= 0 || option.labels != 0 || children.is_empty() {
                break;
            }
            children.truncate(12);
            nodes = children;
        }
        option
    }
    fn allowed(
        &self,
        selected: &[Element],
        row: &Element,
        restored_icon: Option<&Element>,
        parent: &str,
    ) -> bool {
        match selected {
            [] => true,
            [current] if current == row => true,
            [current] => match current.row_url() {
                Some(location) => restored(
                    &location,
                    self.txn.prior.as_ref(),
                    self.origin.as_deref(),
                    parent,
                ),
                None => restored_icon == Some(current),
            },
            _ => false,
        }
    }
}

impl Directories for Walker<'_, '_> {
    fn now(&mut self) -> f64 {
        self.txn.context.now()
    }
    fn wait(&mut self, seconds: f64) {
        pause(seconds);
    }
    fn menu(&mut self, minimum: usize) -> Option<usize> {
        let controls = controls(&self.window.sheet);
        let mut buttons = controls
            .iter()
            .filter(|(e, role)| role == "AXPopUpButton" && e.id() == "where popup");
        let button = &buttons.next()?.0;
        if buttons.next().is_some()
            || !button.enabled()
            || button.children(48).iter().any(|e| e.role() == "AXMenu")
            || !button.actions().iter().any(|s| s == "AXPress")
            || !self.active()
        {
            return None;
        }
        button.timeout(0.16);
        button.perform("AXPress");
        let end = self.now() + 0.75;
        while self.txn.front() && self.now() < end {
            if let Some(menu) = button
                .children(48)
                .into_iter()
                .find(|e| e.role() == "AXMenu")
            {
                let result = self.recent(&menu, button, minimum);
                if result.is_none() && menu.actions().iter().any(|s| s == "AXCancel") {
                    menu.perform("AXCancel");
                }
                return result;
            }
            pause(0.04);
        }
        None
    }
    fn sidebar(&mut self) -> Option<usize> {
        let controls = controls(&self.window.sheet);
        let mut bars = controls.iter().filter(|(e, role)| {
            role == "AXOutline"
                && e.id() != "ListView"
                && matches!(
                    e.text("AXDescription")
                        .or_else(|| e.text("AXTitle"))
                        .as_deref(),
                    Some("边栏" | "側邊欄" | "Sidebar" | "sidebar")
                )
        });
        let bar = &bars.next()?.0;
        if bars.next().is_some() {
            return None;
        }
        let mut rows = bar.many("AXRows", 0, 80);
        if rows.is_empty() {
            rows = bar
                .children(80)
                .into_iter()
                .filter(|e| e.role() == "AXRow")
                .collect();
        }
        let mut choices = vec![];
        for row in &rows {
            if !self.txn.front() {
                return None;
            }
            choices.push(self.sidebar_row(row));
        }
        let (index, level) = itinerary::anchor(&choices, self.route.folders.len())?;
        let row = &rows[index];
        if row.role() != "AXRow"
            || !self.active()
            || !(bar.many("AXRows", 0, 80).contains(row) || bar.children(80).contains(row))
            || !self.txn.front()
        {
            return None;
        }
        let response = if bar.writable("AXSelectedRows") {
            bar.set_only("AXSelectedRows", row)?
        } else if row.writable("AXSelected") {
            row.set_true("AXSelected")
        } else if row.actions().iter().any(|s| s == "AXPress") {
            row.perform("AXPress")
        } else {
            return None;
        };
        response.possible().then_some(level)
    }
    fn prepare(&mut self, level: usize) -> bool {
        self.expected = if self.txn.live() {
            self.route.child(level)
        } else {
            None
        };
        self.expected.is_some()
    }
    fn enter(&mut self, level: usize, until: f64) -> Status {
        if !self.txn.front() {
            return Status::Stale;
        }
        let current = match self.txn.current() {
            Ok(w) => w,
            Err(State::Closed | State::Present) => return Status::Stale,
            Err(_) if matches!(self.window.sheet.id().as_str(), "open-panel" | "save-panel") => {
                return Status::Transition
            }
            Err(_) => return Status::Stale,
        };
        let Some(pane) = &current.pane else {
            return Status::Transition;
        };
        let parent = &self.route.folders[level];
        let child = &self.route.folders[level + 1];
        let restored_icon = if pane.kind == Kind::Icons {
            pane.selection()
                .and_then(|mut rows| (rows.len() == 1).then(|| rows.remove(0)))
                .filter(|e| {
                    e.row_url().is_some_and(|u| {
                        restored(&u, self.txn.prior.as_ref(), self.origin.as_deref(), parent)
                    })
                })
        } else {
            None
        };
        let (Some(row), _) = self.txn.locate(pane, child, until, true) else {
            return Status::NotListed;
        };
        let Some((element, action)) = folder_action(&row, child) else {
            return Status::NotListed;
        };
        if !self.txn.live()
            || !self.active()
            || !current.contains(&element)
            || !pane
                .selection()
                .is_some_and(|s| self.allowed(&s, &row, restored_icon.as_ref(), parent))
            || !element
                .url()
                .is_some_and(|u| u.directory && u.path == *child)
            || self.expected.is_none()
            || self.route.child(level) != self.expected
            || row.row_url().is_none_or(|u| u.path != *child)
            || !self.txn.front()
        {
            return Status::Stale;
        }
        element.timeout(0.35);
        // Never re-open a directory on timeout. The next operation reads.
        element.perform(&action);
        Status::Entered
    }
    fn confirm(&mut self, level: usize) -> Status {
        if !self.txn.front() {
            return Status::Stale;
        }
        let window = match self.txn.current() {
            Ok(t) => t,
            Err(State::Present) => return Status::Stale,
            Err(_) => return Status::Transition,
        };
        let Some(pane) = window.pane else {
            return Status::Transition;
        };
        let child = &self.route.folders[level + 1];
        let seen = pane
            .visible(12)
            .iter()
            .filter_map(Element::row_url)
            .any(|u| u.parent() == Some(child));
        if seen && self.expected.is_some() && self.route.child(level) == self.expected {
            Status::Entered
        } else {
            Status::Transition
        }
    }
}

impl Route {
    pub(super) fn navigate(&self, txn: &Transaction, window: &Window) -> bool {
        let Some(pane) = &window.pane else {
            return false;
        };
        let mut walker = Walker {
            txn,
            window,
            route: self,
            origin: None,
            expected: None,
        };
        if !walker.active() {
            return false;
        }
        walker.origin = pane.displayed_folder();
        self.destination(walker.origin.as_deref()).walk(&mut walker) == itinerary::Result::Completed
    }
    pub(super) fn confirmed(&self, txn: &Transaction, wait: f64) -> bool {
        let end = txn.context.now() + wait;
        loop {
            if !txn.live() {
                return false;
            }
            match txn.current() {
                Ok(current) => {
                    if let Some(pane) = current.pane {
                        let folder = pane.displayed_folder();
                        let permissible = current.host == Host::Save
                            || (current.ok.as_ref().is_some_and(Element::enabled)
                                && pane.selection().is_some_and(|s| s.is_empty()));
                        if folder.as_ref() == self.folders.last() && permissible {
                            let title = controls(&current.sheet)
                                .iter()
                                .find(|(e, r)| r == "AXPopUpButton" && e.id() == "where popup")
                                .and_then(|(e, _)| e.text("AXValue"));
                            if title.is_some_and(|s| {
                                self.label(&s) & (1 << (self.folders.len() - 1)) != 0
                            }) {
                                return txn.live();
                            }
                        }
                    }
                }
                Err(State::Transitioning) => (),
                Err(_) => return false,
            }
            if txn.context.now() >= end {
                return false;
            }
            pause(0.06);
            if txn.context.now() >= end {
                return false;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fs, os::unix::fs::symlink, path::PathBuf};
    struct Fixture(PathBuf);
    impl Fixture {
        fn create() -> Self {
            // Parallel tests can observe the same wall-clock tick on macOS.
            let location = std::env::temp_dir().canonicalize().unwrap().join(format!(
                "qa-route-{}",
                objc2_foundation::NSUUID::UUID().UUIDString()
            ));
            fs::create_dir(&location).unwrap();
            Self(location)
        }
        fn root(&self) -> &str {
            self.0.to_str().unwrap()
        }
        fn make(&self, relative: &str) -> String {
            let path = self.0.join(relative);
            fs::create_dir_all(&path).unwrap();
            path.to_str().unwrap().to_owned()
        }
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    fn location(path: &str, directory: bool) -> Location {
        Location {
            path: path.to_owned(),
            directory,
        }
    }

    #[test]
    fn system_aliases_match_without_following_links_below_them() {
        let fixture = Fixture::create();
        let Some(logical) = fixture.root().strip_prefix("/private") else {
            return;
        };
        assert!(real(logical));
        symlink(fixture.root(), fixture.0.join("alias")).unwrap();
        assert!(!real(&format!("{logical}/alias")));
    }

    #[test]
    fn verified_chain_rejects_a_skipped_or_replaced_folder() {
        let fixture = Fixture::create();
        let parent = fixture.make("桌面 导出");
        let child = fixture.make("桌面 导出/版本 3 #1");
        let route = Route::new(&child, Some(fixture.root()), None, None).unwrap();
        assert_eq!(route.folders, [fixture.root(), &parent, &child]);
        let identity = route.child(1).unwrap();
        assert_ne!(route.child(0).unwrap(), identity);
        assert!(route.child(2).is_none());
        assert_eq!(route.destination(Some(&parent)).current, Some(1));
        let other = fixture.make("桌面 导出/figures/old");
        assert_eq!(route.destination(Some(&other)).common, Some(1));
        assert_eq!(
            route.destination(Some(&fixture.make("Downloads"))).common,
            Some(0)
        );
        fs::rename(&child, fixture.0.join("原目录")).unwrap();
        fs::create_dir(&child).unwrap();
        assert_ne!(route.child(1), Some(identity));
    }
    #[test]
    fn real_directory_only_and_no_unrelated_or_ambiguous_shortcut() {
        let fixture = Fixture::create();
        let root = fixture.root();
        let downloads = fixture.make("Downloads");
        let desktop = fixture.make("Desktop");
        let custom = fixture.make("桌面 导出");
        let labels = [("桌面", None), ("下载", None), ("桌面 导出", None)];
        for (folder, want) in [(&downloads, 1), (&desktop, 0), (&custom, 2)] {
            let route = Route::new(folder, Some(root), Some(&downloads), Some(&desktop)).unwrap();
            let options = labels
                .iter()
                .map(|(name, url)| route.option(name, url.clone()))
                .collect::<Vec<_>>();
            assert_eq!(itinerary::anchor(&options, 2), Some((want, 1)));
            assert_eq!(
                itinerary::anchor(&[options.clone(), options].concat(), 2),
                None
            );
            let foreign = route.option(labels[want].0, Some(location("/elsewhere", true)));
            assert_eq!(itinerary::anchor(&[foreign], 2), None);
            let exact = route.option("Other", Some(location(folder, true)));
            assert_eq!(itinerary::anchor(&[foreign, exact], 2), Some((1, 1)));
        }
        for name in [".hidden", "Doc.app"] {
            let path = fixture.make(name);
            let route = Route::new(&path, Some(root), None, None).unwrap();
            assert!(route.child(0).is_none());
        }
        let link = fixture.0.join("Link");
        symlink(&custom, &link).unwrap();
        for bad in [
            link.to_str().unwrap(),
            "/",
            &fixture.make("line\nbreak"),
            "/tmp/../tmp",
        ] {
            assert!(Route::new(bad, Some(root), None, None).is_none());
        }
    }
    #[test]
    fn only_the_prior_selection_or_a_direct_restored_ancestor_is_allowed() {
        let parent = "/tmp/a";
        let prior = location("/tmp/a/note.pdf", false);
        let origin = Some("/tmp/a/figures/old");
        assert!(restored(
            &location("/tmp/a/figures", true),
            None,
            origin,
            parent
        ));
        assert!(restored(&prior, Some(&prior), None, parent));
        for file in [
            location("/tmp/a/fig", true),
            location("/tmp/a/figures/old", true),
            location("/tmp/a/figures", false),
            location("/tmp/a/other", false),
        ] {
            assert!(!restored(&file, Some(&prior), origin, parent));
        }
    }
}
