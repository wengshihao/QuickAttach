//! Bookmark resolution is identical during setup, after a restart, in
//! Settings and when reconnecting a temporarily unavailable volume.

use crate::darwin::files;
use objc2::{rc::Retained, runtime::Bool};
use objc2_foundation::{
    NSData, NSURLBookmarkCreationOptions, NSURLBookmarkResolutionOptions as Options, NSURL,
};
use quick_core::index::Identity;
use std::ffi::CString;

pub(super) fn resolve(data: &NSData, id: Identity) -> Option<String> {
    if data.is_empty() {
        return None;
    }
    let mut stale = Bool::NO;
    let url = unsafe {
        NSURL::URLByResolvingBookmarkData_options_relativeToURL_bookmarkDataIsStale_error(
            data,
            Options::WithoutUI | Options::WithoutMounting,
            None,
            &mut stale,
        )
    }
    .ok()?;
    if stale.as_bool() || !url.isFileURL() {
        return None;
    }
    let path = url.URLByStandardizingPath()?.path()?.to_string();
    if path == "/" || !path.starts_with('/') {
        return None;
    }
    let c = CString::new(path.as_bytes()).ok()?;
    (files::read(&c, true)?.identity == id).then_some(path)
}

pub(super) fn create(url: &NSURL, check_listing: bool) -> Option<(Retained<NSData>, Identity)> {
    if !url.isFileURL() {
        return None;
    }
    let normalized = url.URLByStandardizingPath()?;
    let path = normalized.path()?.to_string();
    if !path.starts_with('/') || path == "/" {
        return None;
    }
    let c = CString::new(path.as_bytes()).ok()?;
    // Some file providers issue a bookmark even when attempts to read
    // entries fail. Only first-run presets require a directory-list probe.
    let id = if check_listing {
        files::readable_directory(&c)?
    } else {
        files::read(&c, true)?.identity
    };
    let data = normalized
        .bookmarkDataWithOptions_includingResourceValuesForKeys_relativeToURL_error(
            NSURLBookmarkCreationOptions::MinimalBookmark,
            None,
            None,
        )
        .ok()?;
    if check_listing {
        resolve(&data, id)?;
    }
    (files::read(&c, true)?.identity == id).then_some((data, id))
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2_foundation::NSString;
    #[test]
    fn setup_requires_a_listable_directory_and_resolution_is_identity_bound() {
        objc2::rc::autoreleasepool(|_| {
            let base = std::env::temp_dir().join(format!("qa-bookmark-{}", std::process::id()));
            std::fs::create_dir(&base).unwrap();
            let url = |s: &std::path::Path| {
                NSURL::fileURLWithPath_isDirectory(&NSString::from_str(s.to_str().unwrap()), true)
            };
            let (data, id) = create(&url(&base), true).unwrap();
            assert!(resolve(&data, id).is_some());
            assert!(resolve(
                &data,
                Identity {
                    inode: id.inode + 1,
                    ..id
                }
            )
            .is_none());
            let link = base.join("link");
            std::os::unix::fs::symlink(&base, &link).unwrap();
            assert!(create(&url(&link), true).is_none());
            assert!(create(&url(std::path::Path::new("/")), true).is_none());
            std::fs::remove_dir_all(base).unwrap();
        });
    }
}
