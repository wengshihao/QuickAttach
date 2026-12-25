//! Immutable files, shared by the worker and AppKit. A record holds the
//! directory chain that was validated when the user saw it, even if a later
//! publication, settings change or cancelled drag outlives its subscription.
use super::{
    catalog::Document, file_in, grants::QuickAttachDirectory, source::same_directory, DiskStamp,
    Identity,
};
use crate::darwin::{dialog::sample, files, tree::Folder};
use objc2::{
    define_class,
    encode::{Encode, Encoding},
    msg_send,
    rc::Retained,
    runtime::AnyObject,
    AnyThread, DefinedClass, Message,
};
use objc2_foundation::{NSArray, NSObject, NSObjectProtocol, NSProgress, NSString, NSURL};
use quick_core::snapshot::Ranked;
use std::{ffi::CString, sync::Arc};

type Text = Retained<NSString>;
pub(super) struct File {
    folder: Arc<Folder>,
    root: Identity,
    source: Text,
    name: Text,
    leaf: CString,
    url: Retained<NSURL>,
    path: Text,
    key: Text,
    stamp: DiskStamp,
    pick: Ranked,
    temporary: bool,
    cloud: bool,
}

// The two value getters are used by Cocoa renderers. Keep their encodings
// identical to the corresponding repr(C) fields (anonymous C structures).
unsafe impl Encode for DiskStamp {
    const ENCODING: Encoding = Encoding::Struct(
        "?",
        &[
            Encoding::Struct(
                "?",
                &[i32::ENCODING, u32::ENCODING, u64::ENCODING, i64::ENCODING],
            ),
            i64::ENCODING,
            i64::ENCODING,
            i64::ENCODING,
            u32::ENCODING,
            u32::ENCODING,
        ],
    );
}
#[repr(transparent)]
struct Details(Ranked);
unsafe impl Encode for Details {
    const ENCODING: Encoding = Encoding::Struct(
        "?",
        &[
            usize::ENCODING,
            u64::ENCODING,
            i64::ENCODING,
            f64::ENCODING,
            u64::ENCODING,
            u8::ENCODING,
            u8::ENCODING,
        ],
    );
}

fn key(id: Identity) -> Text {
    NSString::from_str(&format!(
        "{}.{}.{}.{}",
        id.device, id.inode, id.birth, id.birth_ns
    ))
}

define_class!(
    #[unsafe(super=NSObject)]
    #[ivars=File]
    pub(super) struct QuickAttachRecord;
    unsafe impl NSObjectProtocol for QuickAttachRecord {
        #[unsafe(method(isEqual:))]
        fn equal(&self, other: Option<&AnyObject>) -> bool {
            other
                .and_then(|o| o.downcast_ref::<Self>())
                .is_some_and(|r| self.equal_version(r))
        }
        #[unsafe(method(hash))]
        fn identity_hash(&self) -> usize {
            self.ivars().key.hash()
        }
    }
    impl QuickAttachRecord {
        #[unsafe(method_id(root))]
        fn root(&self) -> Text {
            key(self.ivars().root)
        }
        #[unsafe(method_id(path))]
        fn path(&self) -> Text {
            self.ivars().path.clone()
        }
        #[unsafe(method_id(name))]
        fn name(&self) -> Text {
            self.ivars().name.clone()
        }
        #[unsafe(method_id(key))]
        fn file_id(&self) -> Text {
            self.ivars().key.clone()
        }
        #[unsafe(method_id(url))]
        fn url(&self) -> Retained<NSURL> {
            self.ivars().url.clone()
        }
        #[unsafe(method(temporary))]
        fn temporary(&self) -> bool {
            self.ivars().temporary
        }
        #[unsafe(method(folder))]
        fn folder(&self) -> *const std::ffi::c_void {
            Arc::as_ptr(&self.ivars().folder).cast()
        }
        #[unsafe(method(stamp))]
        fn stamp(&self) -> DiskStamp {
            self.ivars().stamp
        }
        #[unsafe(method(pick))]
        fn pick(&self) -> Details {
            Details(self.ivars().pick)
        }
        #[unsafe(method_id(reread))]
        fn reread(&self) -> Option<Retained<Self>> {
            self.current()
        }
        #[unsafe(method(valid))]
        fn valid(&self) -> bool {
            let f = self.ivars();
            f.folder.valid() && file_in(&f.folder, &f.leaf).is_some_and(|(stamp, _)| stamp == f.stamp)
        }
        #[unsafe(method(allowed:))]
        fn allowed(&self, entries: &NSArray<QuickAttachDirectory>) -> bool {
            self.permitted(entries)
        }
        #[unsafe(method(sameLocation:))]
        fn same_location(&self, other: Option<&Self>) -> bool {
            other.is_some_and(|r| self.same_path(r))
        }
        #[unsafe(method(samePresentation:))]
        fn same_presentation(&self, other: Option<&Self>) -> bool {
            other.is_some_and(|r| {
                std::ptr::eq(self, r)
                    || self.equal_version(r) && self.appearance(r.ivars().pick, r.ivars().cloud)
            })
        }
        #[unsafe(method_id(stable:))]
        fn stable(&self, progress: Option<&NSProgress>) -> Option<Retained<Self>> {
            self.settled(progress)
        }
    }
);

impl QuickAttachRecord {
    fn from_file(
        folder: Arc<Folder>,
        source: Text,
        leaf: CString,
        stamp: DiskStamp,
        pick: Ranked,
        cloud: bool,
    ) -> Option<Retained<Self>> {
        let root = folder.ancestors().last()?.id;
        let name = NSString::from_str(leaf.to_str().ok()?);
        let path = NSString::from_str(folder.path());
        let url = NSURL::fileURLWithPath_isDirectory(&path, true)
            .URLByAppendingPathComponent_isDirectory(&name, false)?;
        let temporary = source.to_string() == "paste";
        let data = File {
            folder,
            root,
            source,
            name,
            leaf,
            url,
            path,
            key: key(stamp.identity),
            stamp,
            pick,
            temporary,
            cloud,
        };
        let object = Self::alloc().set_ivars(data);
        Some(unsafe { msg_send![super(object), init] })
    }
    fn read(folder: Arc<Folder>, source: Text, name: CString) -> Option<Retained<Self>> {
        let (stamp, cloud) = file_in(&folder, &name)?;
        let pick = Ranked {
            recent: stamp.modified,
            ..Default::default()
        };
        Self::from_file(folder, source, name, stamp, pick, cloud)
    }
    fn open(url: &NSURL, source: &NSString) -> Option<Retained<Self>> {
        if !url.isFileURL() {
            return None;
        }
        let path = CString::new(url.URLByDeletingLastPathComponent()?.path()?.to_string()).ok()?;
        if !path.to_bytes().starts_with(b"/") || path.to_bytes().ends_with(b"/") {
            return None;
        }
        let id = files::read(&path, true)?.identity;
        let folder = Arc::new(Folder {
            source: 0,
            path,
            id,
            parent: None,
        });
        Self::read(
            folder,
            source.retain(),
            CString::new(url.lastPathComponent()?.to_string()).ok()?,
        )
    }
    fn current(&self) -> Option<Retained<Self>> {
        let f = self.ivars();
        if !f.folder.valid() {
            return None;
        }
        Self::read(f.folder.clone(), f.source.clone(), f.leaf.clone())
    }
    fn settled(&self, progress: Option<&NSProgress>) -> Option<Retained<Self>> {
        let f = self.ivars();
        let version = sample(&f.folder, &f.leaf, f.stamp, f.temporary, || {
            !progress.is_some_and(NSProgress::isCancelled)
        })?;
        if version == f.stamp {
            return Some(self.retain());
        }
        self.current()
            .filter(|entry| entry.ivars().stamp == version)
    }
    fn same_path(&self, r: &Self) -> bool {
        let (a, b) = (self.ivars(), r.ivars());
        std::ptr::eq(self, r)
            || a.source == b.source && a.leaf == b.leaf && same_directory(&a.folder, &b.folder)
    }
    fn equal_version(&self, r: &Self) -> bool {
        self.ivars().stamp == r.ivars().stamp && self.same_path(r)
    }
    fn appearance(&self, pick: Ranked, cloud: bool) -> bool {
        let f = self.ivars();
        let old = f.pick;
        f.cloud == cloud
            && old.recent == pick.recent
            && old.conflict == pick.conflict
            && old.observed == pick.observed
            && old.pinned == pick.pinned
    }
    fn permitted(&self, entries: &NSArray<QuickAttachDirectory>) -> bool {
        let f = self.ivars();
        if f.temporary {
            return true;
        }
        let nested = f.root != f.folder.id;
        let mut found = false;
        for directory in entries.iter() {
            let id = directory.identity();
            if directory.source_id() == &*f.source {
                found =
                    directory.enabled() && id == Some(f.root) && (!nested || directory.recursive());
            }
            if nested
                && f.folder
                    .ancestors()
                    .any(|p| p.parent.is_some() && Some(p.id) == id)
            {
                return false;
            }
        }
        found
    }
    pub(super) fn published(
        previous: Option<&Retained<Self>>,
        doc: &Document,
        pick: Ranked,
        source: &NSString,
    ) -> Option<Retained<Self>> {
        // Inode alone cannot identify which name or grant to use for hard
        // links. A ranking revision need not change on a parent rename.
        if let Some(row) = previous {
            let old = row.ivars();
            if old.pick.revision == pick.revision
                && old.stamp == doc.stamp
                && row.appearance(pick, doc.cloud)
                && old.leaf.as_bytes() == doc.name.as_ref()
                && &*old.source == source
                && same_directory(&doc.folder, &old.folder)
            {
                return Some(row.clone());
            }
        }
        let name = CString::new(doc.name.as_ref()).ok()?;
        Self::from_file(
            doc.folder.clone(),
            source.retain(),
            name,
            doc.stamp,
            pick,
            doc.cloud,
        )
    }
}

type Labels = objc2_foundation::NSDictionary<NSString, NSString>;

/// Deduplicate immutable parent paths before bridging display strings. A
/// reorder can reuse the entire label map, but adding or removing a parent
/// can change the minimal disambiguating suffix for any of the other rows.
#[no_mangle]
pub(super) extern "C" fn qa_folder_labels(
    rows: &NSArray<QuickAttachRecord>,
    previous: Option<&Labels>,
) -> *mut Labels {
    let records = rows.to_vec();
    let mut paths = std::collections::HashSet::with_capacity(records.len());
    let mut unique = Vec::new();
    for row in &records {
        let file = row.ivars();
        let path = file.folder.path();
        if paths.insert(path) {
            unique.push((path, &*file.path))
        }
    }
    if let Some(cache) = previous {
        if cache.count() == unique.len()
            && unique
                .iter()
                .all(|(_, key)| cache.objectForKey(key).is_some())
        {
            return Retained::into_raw(cache.retain());
        }
    }
    let (paths, keys): (Vec<_>, Vec<_>) = unique.into_iter().unzip();
    let names = crate::darwin::appearance::labels(&paths)
        .iter()
        .map(|name| NSString::from_str(name))
        .collect::<Vec<_>>();
    Retained::into_raw(Labels::from_retained_objects(&keys, &names))
}

#[no_mangle]
pub(super) extern "C" fn qa_record(
    url: Option<&NSURL>,
    source: Option<&NSString>,
) -> *mut QuickAttachRecord {
    url.zip(source)
        .and_then(|(u, s)| QuickAttachRecord::open(u, s))
        .map_or(std::ptr::null_mut(), Retained::into_raw)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn a_reused_revision_must_still_name_the_right_link_and_source() {
        objc2::rc::autoreleasepool(|_| {
            let base = std::env::temp_dir().join(format!("qa-links-{}", std::process::id()));
            fs::create_dir(&base).unwrap();
            fs::write(base.join("a.pdf"), b"file").unwrap();
            fs::hard_link(base.join("a.pdf"), base.join("b.pdf")).unwrap();
            let path = CString::new(base.to_str().unwrap()).unwrap();
            let folder = Arc::new(Folder {
                id: files::read(&path, true).unwrap().identity,
                source: 0,
                path,
                parent: None,
            });
            let (stamp, cloud) = file_in(&folder, c"a.pdf").unwrap();
            let mut doc = Document {
                name: b"a.pdf".to_vec().into_boxed_slice(),
                folder,
                stamp,
                cloud,
                session: 0,
                observed: None,
            };
            let pick = Ranked {
                revision: 1,
                ..Ranked::default()
            };
            let source = NSString::from_str("one");
            let original = QuickAttachRecord::published(None, &doc, pick, &source).unwrap();
            let again = QuickAttachRecord::published(Some(&original), &doc, pick, &source).unwrap();
            assert!(std::ptr::eq(&*original, &*again));
            let changed = QuickAttachRecord::published(
                Some(&original),
                &doc,
                pick,
                &NSString::from_str("two"),
            )
            .unwrap();
            assert!(!changed.same_path(&original));
            doc.name = b"b.pdf".to_vec().into_boxed_slice();
            let other = QuickAttachRecord::published(Some(&original), &doc, pick, &source).unwrap();
            assert!(!other.equal_version(&original));
            assert_eq!(
                other.ivars().url.lastPathComponent().unwrap().to_string(),
                "b.pdf"
            );
            fs::remove_file(base.join("a.pdf")).unwrap();
            assert!(original.current().is_none());
            assert!(other.current().is_some());
            fs::remove_dir_all(base).unwrap();
        });
    }
}
