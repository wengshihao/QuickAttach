//! Ask macOS about packages, aliases and ubiquitous items only for traversed
//! subdirectories and shortlisted files. No Finder process or file read.
use std::{
    ffi::{c_void, CStr},
    ptr::{self, NonNull},
};
type Ref = *const c_void;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFURLCreateFromFileSystemRepresentation(
        allocator: Ref,
        bytes: *const u8,
        len: isize,
        folder: u8,
    ) -> Ref;
    fn CFURLCopyResourcePropertiesForKeys(url: Ref, keys: Ref, error: *mut Ref) -> Ref;
    fn CFArrayCreate(allocator: Ref, values: *const Ref, count: isize, callbacks: Ref) -> Ref;
    fn CFDictionaryGetValue(dict: Ref, key: Ref) -> Ref;
    fn CFRelease(value: Ref);
    fn CFEqual(left: Ref, right: Ref) -> u8;
    static kCFBooleanTrue: Ref;
    static kCFBooleanFalse: Ref;
    static kCFURLIsHiddenKey: Ref;
    static kCFURLIsPackageKey: Ref;
    static kCFURLIsAliasFileKey: Ref;
    static kCFURLIsUbiquitousItemKey: Ref;
    static kCFURLUbiquitousItemDownloadingStatusKey: Ref;
    static kCFURLUbiquitousItemDownloadingStatusCurrent: Ref;
    static kCFURLIsSymbolicLinkKey: Ref;
    static kCFURLIsVolumeKey: Ref;
}

struct Owned(NonNull<c_void>);
impl Owned {
    unsafe fn take(value: Ref) -> Option<Self> {
        NonNull::new(value.cast_mut()).map(Self)
    }
    fn raw(&self) -> Ref {
        self.0.as_ptr()
    }
}
impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.raw()) }
    }
}

/// Only static system keys survive a call. A fresh CFURL is required on
/// every inspection because the OS caches metadata on the URL itself.
pub(super) struct Properties {
    files: Owned,
    folders: Owned,
}
impl Properties {
    pub fn new() -> Option<Self> {
        unsafe {
            let keys = [
                kCFURLIsHiddenKey,
                kCFURLIsPackageKey,
                kCFURLIsAliasFileKey,
                kCFURLIsUbiquitousItemKey,
                kCFURLUbiquitousItemDownloadingStatusKey,
                kCFURLIsSymbolicLinkKey,
                kCFURLIsVolumeKey,
            ];
            let list = |count| {
                Owned::take(CFArrayCreate(
                    ptr::null(),
                    keys.as_ptr(),
                    count,
                    ptr::null(),
                ))
            };
            Some(Self {
                files: list(5)?,
                folders: list(7)?,
            })
        }
    }

    /// None rejects an inaccessible item. A positive result means its
    /// availability may change independently of any filesystem timestamp.
    pub fn check(&self, path: &CStr, folder: bool) -> Option<bool> {
        let keys = if folder { &self.folders } else { &self.files };
        unsafe {
            let bytes = path.to_bytes();
            let url = Owned::take(CFURLCreateFromFileSystemRepresentation(
                ptr::null(),
                bytes.as_ptr(),
                bytes.len() as isize,
                folder.into(),
            ))?;
            let props = Owned::take(CFURLCopyResourcePropertiesForKeys(
                url.raw(),
                keys.raw(),
                ptr::null_mut(),
            ))?;
            let get = |key| CFDictionaryGetValue(props.raw(), key);
            let yes = |key| get(key) == kCFBooleanTrue;
            if yes(kCFURLIsHiddenKey)
                || yes(kCFURLIsPackageKey)
                || yes(kCFURLIsAliasFileKey)
                || (folder
                    && (get(kCFURLIsPackageKey) != kCFBooleanFalse
                        || yes(kCFURLIsSymbolicLinkKey)
                        || yes(kCFURLIsVolumeKey)))
            {
                return None;
            }
            let cloud = yes(kCFURLIsUbiquitousItemKey);
            if cloud {
                let status = get(kCFURLUbiquitousItemDownloadingStatusKey);
                if status.is_null()
                    || CFEqual(status, kCFURLUbiquitousItemDownloadingStatusCurrent) == 0
                {
                    return None;
                }
            }
            Some(cloud)
        }
    }
}
