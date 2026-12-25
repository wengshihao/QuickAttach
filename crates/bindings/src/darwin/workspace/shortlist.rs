//! The picker can check a pre-existing browser selection without asking
//! AppKit to reconstruct an index or scanning the filesystem on the UI thread.
use super::{canonical, file_in, DiskStamp};
use crate::darwin::tree::Folder;
use std::{
    cell::RefCell,
    ffi::{CStr, CString},
    sync::{Arc, RwLock, Weak},
};

struct Entry {
    folder: Arc<Folder>,
    name: CString,
    stamp: DiskStamp,
}
#[derive(Default, Clone)]
pub(in crate::darwin) struct Shortlist(Arc<[Entry]>);
pub(in crate::darwin) struct Known(Arc<RwLock<Shortlist>>);
thread_local! {
    // An obsolete worker can only publish into its own subscription.
    static LIVE:RefCell<Weak<RwLock<Shortlist>>>=RefCell::default();
}
impl Known {
    pub(super) fn new() -> Self {
        let value = Self(Arc::default());
        LIVE.with(|slot| slot.replace(Arc::downgrade(&value.0)));
        value
    }
    pub(super) fn publish<'a>(
        &self,
        items: impl Iterator<Item = (Arc<Folder>, &'a [u8], DiskStamp)>,
    ) {
        let files = items
            .filter_map(|(folder, name, stamp)| {
                Some(Entry {
                    folder,
                    name: CString::new(name).ok()?,
                    stamp,
                })
            })
            .collect();
        if let Ok(mut data) = self.0.write() {
            *data = Shortlist(files);
        }
    }
}
impl Shortlist {
    pub(in crate::darwin) fn latest() -> Self {
        LIVE.with(|slot| slot.borrow().upgrade()?.read().ok().map(|r| r.clone()))
            .unwrap_or_default()
    }
    pub(in crate::darwin) fn contains(&self, original: &CStr) -> bool {
        let Some((dir, name)) = original.to_str().ok().and_then(|s| s.rsplit_once('/')) else {
            return false;
        };
        let parent = canonical(dir);
        let leaf = canonical(name);
        self.0.iter().any(|entry| {
            entry.name.to_str().is_ok_and(|s| canonical(s) == leaf)
                && canonical(entry.folder.path()) == parent
                && entry.folder.valid()
                && file_in(&entry.folder, &entry.name)
                    .is_some_and(|(value, _)| value == entry.stamp)
        })
    }
}
