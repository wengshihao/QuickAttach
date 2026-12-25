//! Single-owner dialog service. Read, settle and choose share one native
//! window. The UI gets geometry and a retained identity for dismissal only.
//! Neither a host code nor a path supplied by the caller chooses an AX target.
use super::{element::Element, transaction, Probe, State, Window};
use crate::darwin::{
    scan::DiskStamp,
    tree::{child_path, Folder},
    workspace::file_in,
};

use quick_core::{
    activation::{Host, Scope},
    navigation::Outcome,
    picker::RETRIES,
};
use std::{
    ffi::{CStr, CString},
    thread,
    time::Duration,
};

#[derive(Default)]
pub(super) struct Session {
    process: Option<Probe>,
    last: Option<Window>,
    report: Option<&'static str>,
}

impl Session {
    pub(super) fn log(&mut self, enabled: bool, text: &'static str) {
        if enabled && self.report != Some(text) {
            println!("AX {text}");
            self.report = Some(text);
        }
    }
    pub(super) fn observe(
        &mut self,
        pid: i32,
        scope: Scope,
        prior: Option<&Element>,
        valid: impl Fn() -> bool,
        known: impl Fn(&CStr) -> bool,
    ) -> Result<Window, State> {
        if !valid() || pid == std::process::id() as i32 || scope == Scope::Off {
            return Err(State::Absent);
        }
        if self.process.as_ref().map(|p| p.pid) != Some(pid) {
            self.last = None;
            self.process = Probe::new(pid);
        }
        let process = self.process.as_ref().ok_or(State::Absent)?;
        let read = || {
            let target = process.read(scope, true)?;
            if !target.eligible(prior == Some(&target.sheet), |location| {
                !location.directory && CString::new(location.path.as_str()).is_ok_and(|s| known(&s))
            }) {
                return Err(State::Transitioning);
            }
            Ok(target)
        };
        // A view-mode switch removes its controls for a fraction of a frame.
        // Retry only that case, never a nested sheet or closed dialog.
        match read() {
            Err(State::Transitioning) if prior.is_some() && valid() => {
                thread::sleep(Duration::from_secs_f64(RETRIES[0]));
                if valid() {
                    read()
                } else {
                    Err(State::Absent)
                }
            }
            other => other,
        }
    }
}

// Revalidation preserves identity across an in-place save. Replacing a
// file, crossing a symlink or expiring a temporary file invalidates a click.
pub(in crate::darwin) fn sample(
    folder: &Folder,
    name: &CStr,
    original: DiskStamp,
    temporary: bool,
    valid: impl Fn() -> bool,
) -> Option<DiskStamp> {
    let mut previous = None;
    for attempt in 0..5 {
        if attempt > 0 {
            thread::sleep(Duration::from_millis(110));
        }
        if !valid() || !folder.valid() {
            return None;
        }
        let (now, _) = file_in(folder, name)?;
        if now.identity != original.identity {
            return None;
        }
        if attempt == 0 && now == original || previous == Some(now) {
            return Some(now);
        }
        if temporary {
            return None;
        }
        previous = Some(now);
    }
    None
}

/// A click retains the source and version the user saw. The worker builds
/// the path itself, from the same folder used by the file watcher.
pub(super) struct Click {
    pub folder: std::sync::Arc<Folder>,
    pub name: CString,
    pub stamp: DiskStamp,
    pub temporary: bool,
}

impl Session {
    pub(super) fn remember(&mut self, window: Option<Window>) {
        self.last = window;
    }

    pub(super) fn choose(
        &self,
        pid: i32,
        sheet: &Element,
        click: &Click,
        local: bool,
        valid: impl Fn() -> bool,
    ) -> (Outcome, Option<DiskStamp>, bool) {
        let (Some(probe), Some(prior)) = (&self.process, &self.last) else {
            return (Outcome::Stale, None, false);
        };
        if pid != probe.pid || &prior.sheet != sheet || !valid() {
            return (Outcome::Stale, None, false);
        }
        let folder = &*click.folder;
        let version = sample(folder, &click.name, click.stamp, click.temporary, &valid);
        let result = version
            .and_then(|stamp| {
                if !valid() {
                    return None;
                }
                if prior.host == Host::Finder {
                    return probe
                        .read(Scope::All, false)
                        .is_ok_and(|fresh| fresh.host == Host::Finder && fresh.sheet == *sheet)
                        .then_some(Outcome::Navigated);
                }
                let path = child_path(&folder.path, click.name.to_bytes())?;
                Some(transaction::choose(
                    probe, prior, local, &path, stamp, folder, &valid,
                ))
            })
            .unwrap_or(Outcome::Stale);
        let changed =
            !folder.valid() || file_in(folder, &click.name).map(|r| r.0) != Some(click.stamp);
        (result, version, changed)
    }
}
