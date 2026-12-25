//! User-selected directories. Bookmarks are opaque and may refer to volumes
//! that are currently offline. Loading preferences must not mount or list them.
use super::{bookmarks, identity, Identity};
use objc2::{define_class, msg_send, rc::Retained, AnyThread, DefinedClass};
use objc2_foundation::{
    NSArray, NSData, NSMutableArray, NSObject, NSObjectProtocol, NSString, NSUserDefaults, NSURL,
    NSUUID,
};
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(Serialize, Deserialize)]
struct Stored {
    id: String,
    key: String,
    data: String,
    enabled: bool,
    // Earlier releases only wrote this field for an explicit user choice.
    #[serde(default = "include_children")]
    subfolders: bool,
}

fn include_children() -> bool {
    true
}

pub(super) struct Directory {
    id: Retained<NSString>,
    key: Retained<NSString>,
    identity: Option<Identity>,
    bookmark: Retained<NSData>,
    enabled: AtomicBool,
    nested: AtomicBool,
}

define_class!(
    #[unsafe(super=NSObject)]
    #[ivars=Directory]
    pub(super) struct QuickAttachDirectory;
    unsafe impl NSObjectProtocol for QuickAttachDirectory {}
    impl QuickAttachDirectory {
        #[unsafe(method_id(identifier))]
        fn identifier(&self) -> Retained<NSString> {
            self.ivars().id.clone()
        }
        #[unsafe(method_id(key))]
        fn key(&self) -> Retained<NSString> {
            self.ivars().key.clone()
        }
        #[unsafe(method_id(bookmark))]
        fn bookmark(&self) -> Retained<NSData> {
            self.ivars().bookmark.clone()
        }
        #[unsafe(method(enabled))]
        fn is_enabled(&self) -> bool {
            self.enabled()
        }
        #[unsafe(method(setEnabled:))]
        fn set_enabled(&self, value: bool) {
            self.ivars().enabled.store(value, Ordering::Relaxed);
        }
        #[unsafe(method(nested))]
        fn is_nested(&self) -> bool {
            self.recursive()
        }
        #[unsafe(method(setNested:))]
        fn set_nested(&self, value: bool) {
            self.ivars().nested.store(value, Ordering::Relaxed);
        }
        #[unsafe(method_id(path))]
        fn path(&self) -> Option<Retained<NSString>> {
            self.identity()
                .and_then(|id| bookmarks::resolve(&self.ivars().bookmark, id))
                .map(|path| NSString::from_str(&path))
        }
    }
);

impl QuickAttachDirectory {
    fn new(
        id: Retained<NSString>,
        key: &str,
        bookmark: Retained<NSData>,
        enabled: bool,
        nested: bool,
    ) -> Retained<Self> {
        let state = Directory {
            id,
            key: NSString::from_str(key),
            identity: identity(key),
            bookmark,
            enabled: AtomicBool::new(enabled),
            nested: AtomicBool::new(nested),
        };
        let object = Self::alloc().set_ivars(state);
        unsafe { msg_send![super(object), init] }
    }
    pub(super) fn source_id(&self) -> &NSString {
        &self.ivars().id
    }
    pub(super) fn identity(&self) -> Option<Identity> {
        self.ivars().identity
    }
    pub(super) fn enabled(&self) -> bool {
        self.ivars().enabled.load(Ordering::Relaxed)
    }
    pub(super) fn recursive(&self) -> bool {
        self.ivars().nested.load(Ordering::Relaxed)
    }
    pub(super) fn data(&self) -> Vec<u8> {
        self.ivars().bookmark.to_vec()
    }

    fn restore(row: Stored) -> Option<Retained<Self>> {
        if row.key.contains('\0') {
            return None;
        }
        let bookmark = quick_distribution::decode(&row.data).ok()?;
        Some(Self::new(
            NSString::from_str(&row.id),
            &row.key,
            NSData::with_bytes(&bookmark),
            row.enabled,
            row.subfolders,
        ))
    }

    fn stored(&self) -> Stored {
        Stored {
            id: self.ivars().id.to_string(),
            key: self.ivars().key.to_string(),
            data: quick_distribution::encode(&self.data()),
            enabled: self.enabled(),
            subfolders: self.recursive(),
        }
    }
}

fn deserialize(data: &[u8]) -> Vec<Retained<QuickAttachDirectory>> {
    // One corrupt entry should not silently reset all of the user's choices.
    let Ok(rows) = serde_json::from_slice::<Vec<serde_json::Value>>(data) else {
        return vec![];
    };
    rows.into_iter()
        .filter_map(|v| serde_json::from_value(v).ok())
        .filter_map(QuickAttachDirectory::restore)
        .collect()
}

#[no_mangle]
pub(super) extern "C" fn qa_directory(
    url: &NSURL,
    nested: bool,
    verify: bool,
) -> *mut QuickAttachDirectory {
    let Some((bookmark, id)) = bookmarks::create(url, verify) else {
        return std::ptr::null_mut();
    };
    let key = format!("{}.{}.{}.{}", id.device, id.inode, id.birth, id.birth_ns);
    Retained::into_raw(QuickAttachDirectory::new(
        NSUUID::UUID().UUIDString(),
        &key,
        bookmark,
        true,
        nested,
    ))
}
#[no_mangle]
pub(super) extern "C" fn qa_directories(
    defaults: &NSUserDefaults,
) -> *mut NSMutableArray<QuickAttachDirectory> {
    let rows = defaults
        .dataForKey(&NSString::from_str("sources"))
        .map(|data| deserialize(&data.to_vec()))
        .unwrap_or_default();
    Retained::into_raw(NSMutableArray::from_retained_slice(&rows))
}
#[no_mangle]
pub(super) extern "C" fn qa_save_directories(
    defaults: &NSUserDefaults,
    grants: &NSArray<QuickAttachDirectory>,
) -> bool {
    let rows = grants.iter().map(|g| g.stored()).collect::<Vec<_>>();
    let Ok(data) = serde_json::to_vec(&rows) else {
        return false;
    };
    unsafe {
        defaults.setObject_forKey(
            Some(&NSData::with_bytes(&data)),
            &NSString::from_str("sources"),
        );
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn mixed_versions_keep_offline_and_disabled_directories_in_order() {
        objc2::rc::autoreleasepool(|_| {
            let bytes = br#"[{"id":"first","key":"-1.47.10.30","enabled":false,"data":"YWJj"},
            {"id":"broken","key":"0.1.2.3","enabled":true,"data":"!"},
            null,{"id":"cut","key":"0.1.2.3\u0000x","enabled":true,"data":"YQ=="},
            {"id":"second","key":"0.1.2.3","enabled":true,"data":"YQ==","subfolders":false}]"#;
            let rows = deserialize(bytes);
            assert_eq!(rows.len(), 2);
            let encoded =
                serde_json::to_vec(&rows.iter().map(|g| g.stored()).collect::<Vec<_>>()).unwrap();
            let values = deserialize(&encoded);
            assert_eq!(values[0].stored().id, "first");
            assert_eq!(values[0].identity().unwrap().device, -1);
            assert_eq!(values[0].data(), b"abc");
            assert!(!values[0].enabled() && values[0].recursive());
            assert_eq!(values[1].stored().id, "second");
            assert!(values[1].enabled() && !values[1].recursive());
            assert!(deserialize(b"{}").is_empty());
        })
    }
}
