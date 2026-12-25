//! The scanner, picker, previews and drag source share immutable directory
//! capabilities. A retained folder is independent of the lifetime of the
//! subscription that published it. No file descriptor is held by idle rows.
use super::Properties;
use crate::darwin::{
    files,
    scan::DiskStamp,
    tree::{canonical, child_path, Folder},
};
use std::ffi::CStr;
thread_local! {
    static CHECKS:Option<Properties>=Properties::new();
}

pub(in crate::darwin) fn file_in(folder: &Folder, name: &CStr) -> Option<(DiskStamp, bool)> {
    let path = child_path(&folder.path, name.to_bytes())?;
    let stamp = files::read(&path, false)?;
    let cloud = CHECKS.with(|cache| cache.as_ref()?.check(&path, false))?;
    Some((stamp, cloud))
}

pub(super) fn same_directory(a: &Folder, b: &Folder) -> bool {
    // Ordinals are local to an index generation. The caller compares grant IDs.
    let mut left = a.ancestors();
    let mut right = b.ancestors();
    loop {
        match (left.next(), right.next()) {
            (None, None) => return true,
            (Some(l), Some(r)) if std::ptr::eq(l, r) => return true,
            (Some(l), Some(r))
                if l.id == r.id
                    && (l.path == r.path || canonical(l.path()) == canonical(r.path())) => {}
            _ => return false,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{ffi::CString, fs, os::unix::fs::symlink, sync::Arc};
    #[test]
    fn retained_descendant_rejects_a_swapped_parent_even_for_the_same_inode() {
        objc2::rc::autoreleasepool(|_| {
            let temp = std::env::temp_dir().join(format!("qa-ancestor-{}", std::process::id()));
            fs::create_dir(&temp).unwrap();
            let path = CString::new(temp.to_str().unwrap()).unwrap();
            let root = Arc::new(Folder {
                source: 0,
                id: files::read(&path, true).unwrap().identity,
                path,
                parent: None,
            });
            let sub = temp.join("School");
            fs::create_dir(&sub).unwrap();
            fs::write(sub.join("result.pdf"), b"file").unwrap();
            let rules = crate::darwin::tree::Rules {
                properties: Properties::new().unwrap(),
                excluded: Default::default(),
            };
            let folder = root.child(b"School", &rules).unwrap();
            drop(root);
            let name = c"result.pdf";
            assert!(file_in(&folder, c"../School/result.pdf").is_none());
            let info = file_in(&folder, name).unwrap().0;
            let matches =
                || folder.valid() && file_in(&folder, name).is_some_and(|(stamp, _)| stamp == info);
            assert!(matches());
            let old = temp.join("Previous");
            fs::rename(&sub, &old).unwrap();
            symlink(&old, &sub).unwrap();
            assert!(!matches());
            fs::remove_dir_all(temp).unwrap();
        });
    }
}
