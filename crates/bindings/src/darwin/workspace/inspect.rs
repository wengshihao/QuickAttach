//! Synchronous, read-only inspections for the offline benchmark and smoke
//! harness. Production builds only use the asynchronous subscription.
use super::{identity, DiskStamp, Identity, Published, Root, Workspace};
use crate::darwin::{events::NATIVE, tree::Folder};
use objc2_foundation::NSData;
use std::{
    ffi::{c_char, c_void, CStr, CString},
    sync::Arc,
};

#[repr(C)]
#[derive(Default)]
pub struct Parent {
    path: *const c_char,
    source: usize,
    id: Identity,
    root: Identity,
    handle: *const Folder,
}
impl Parent {
    pub(super) fn retain(folder: &Arc<Folder>, ordinal: usize) -> Self {
        let root = folder.ancestors().last().unwrap_or(folder);
        Parent {
            path: folder.path.as_ptr(),
            source: ordinal,
            id: folder.id,
            root: root.id,
            handle: Arc::into_raw(folder.clone()),
        }
    }
}

/// # Safety
/// Each non-null parent returned to AppKit owns exactly one strong reference.
#[no_mangle]
pub unsafe extern "C" fn qa_source_release(raw: *const Folder) {
    if !raw.is_null() {
        drop(Arc::from_raw(raw))
    }
}
#[no_mangle]
pub extern "C" fn qa_source_valid(folder: &Folder) -> bool {
    folder.valid()
}

#[no_mangle]
pub unsafe extern "C" fn qa_bookmark_resolve(data: &NSData, raw: *const c_char) -> Parent {
    let Some(key) = CStr::from_ptr(raw).to_str().ok().and_then(identity) else {
        return Parent::default();
    };
    let Some(path) = super::bookmarks::resolve(data, key) else {
        return Parent::default();
    };
    let folder = std::sync::Arc::new(crate::darwin::tree::Folder {
        source: 0,
        path: CString::new(path).unwrap(),
        id: key,
        parent: None,
    });
    Parent::retain(&folder, 0)
}
// ABI: one owned workspace per serial executor. All returned strings are
// immutable borrows ending at the next mutation. Slots are not identities.
#[repr(C)]
#[derive(Default)]
pub struct Item {
    name: *const u8,
    length: usize,
    parent: usize,
    previous: isize,
    stamp: DiskStamp,
    observed_at: i64,
    observed: u8,
    cloud: u8,
}
#[no_mangle]
pub extern "C" fn qa_files_create() -> *mut Workspace {
    Workspace::new().map_or(std::ptr::null_mut(), |v| Box::into_raw(Box::new(v)))
}

/// # Safety
/// Consume one live, exclusively owned workspace.
#[no_mangle]
pub unsafe extern "C" fn qa_files_destroy(ptr: *mut Workspace) {
    if !ptr.is_null() {
        drop(Box::from_raw(ptr));
    }
}

/// # Safety
/// Valid grant key and exclusive workspace, prior to scanning.
#[no_mangle]
pub unsafe extern "C" fn qa_files_exclude(ptr: &mut Workspace, key: *const c_char) -> bool {
    let Ok(key) = CStr::from_ptr(key).to_str() else {
        return false;
    };
    let Some(id) = identity(key) else {
        return false;
    };
    ptr.rules.excluded.insert(id);
    true
}
/// # Safety
/// Path belongs to the just-resolved bookmark. Root slots are never reassigned.
#[no_mangle]
pub unsafe extern "C" fn qa_files_root(
    ptr: &mut Workspace,
    slot: usize,
    path: *const c_char,
    id: Identity,
    recursive: bool,
) -> bool {
    let Ok(path) = CStr::from_ptr(path).to_str() else {
        return false;
    };
    let Some(root) = Root::new(slot, path, id, recursive, NATIVE) else {
        return false;
    };
    if slot == ptr.roots.len() {
        ptr.roots.push(root);
        return true;
    }
    let Some(old) = ptr.roots.get_mut(slot) else {
        return false;
    };
    if old.folder.id != id {
        return false;
    }
    if old.folder != root.folder {
        *old = root;
    }
    true
}

type Cancel = unsafe extern "C" fn(*mut c_void) -> bool;
#[no_mangle]
pub extern "C" fn qa_files_count(ptr: &Workspace) -> usize {
    ptr.published.rows.scan.files.len()
}

#[no_mangle]
pub extern "C" fn qa_files_item(ptr: &Workspace, index: usize) -> Item {
    let rows = &ptr.published.rows.scan;
    let Some(row) = rows.files.get(index) else {
        return Item::default();
    };
    let meta = ptr
        .published
        .metadata
        .get(index)
        .copied()
        .unwrap_or_default();
    let name = rows.name(row);
    Item {
        name: name.as_ptr(),
        length: name.len(),
        parent: row.parent,
        stamp: row.stamp,
        previous: meta.previous.map_or(-1, |v| v as isize),
        cloud: meta.cloud.into(),
        observed: meta.observed.is_some().into(),
        observed_at: meta.observed.unwrap_or_default(),
    }
}

#[no_mangle]
pub extern "C" fn qa_files_parent(ptr: &Workspace, index: usize) -> Parent {
    ptr.published
        .rows
        .folders
        .get(index)
        .map_or_else(Parent::default, |f| Parent::retain(f, f.source))
}

/// # Safety
/// Run a read-only metadata inspection on a separate workspace. If a
/// specific directory is requested it must be a descendant of the first root.
#[no_mangle]
pub unsafe extern "C" fn qa_files_inspect(
    ptr: &mut Workspace,
    path: *const c_char,
    ctx: *mut c_void,
    stop: Cancel,
) -> bool {
    let Some(root) = ptr.roots.first() else {
        return false;
    };
    ptr.published = Published::default();
    let rows = &mut ptr.published.rows;
    if path.is_null() {
        return rows.walk(root.folder.clone(), &ptr.rules, root.recursive, &|| {
            stop(ctx)
        });
    }
    let Ok(path) = CStr::from_ptr(path).to_str() else {
        return false;
    };
    let Some(folder) = root.resolve(path, &ptr.rules) else {
        return false;
    };
    rows.register(&folder);
    true
}
