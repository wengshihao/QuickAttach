//! The only way to reach a descendant is via a verified direct child of an
//! existing grant. Directory names in notifications never create grants.
use super::{
    events::{Journal, Masks},
    files,
    properties::Properties,
    scan::{allowed, DiskStamp, Leaf, Scan},
};
use quick_core::index::Identity;
use std::{
    borrow::Cow,
    collections::{HashMap, HashSet},
    ffi::{CStr, CString},
    os::unix::ffi::OsStrExt,
    path::Path,
    sync::Arc,
};
use unicode_normalization::UnicodeNormalization;

pub(super) fn canonical(path: &str) -> Cow<'_, str> {
    if path.is_ascii() {
        Cow::Borrowed(path)
    } else {
        Cow::Owned(path.nfc().collect())
    }
}

#[derive(Eq, PartialEq, Debug)]
pub(super) struct Folder {
    pub source: usize,
    pub path: CString,
    pub id: Identity,
    pub parent: Option<Arc<Folder>>,
}

pub(super) fn child_path(path: &CStr, name: &[u8]) -> Option<CString> {
    if !allowed(name) || name.contains(&b'/') || name.contains(&0) {
        return None;
    }
    let prefix = path.to_bytes();
    let mut raw = Vec::with_capacity(prefix.len() + name.len() + 2);
    raw.extend_from_slice(prefix);
    raw.push(b'/');
    raw.extend_from_slice(name);
    CString::new(raw).ok()
}

impl Folder {
    pub(super) fn path(&self) -> &str {
        // Roots arrive as UTF-8. Both enumeration backends reject invalid names.
        self.path.to_str().expect("verified directory name")
    }

    pub fn valid(&self) -> bool {
        self.ancestors()
            .all(|f| files::read(&f.path, true).is_some_and(|s| s.identity == f.id))
    }

    pub fn ancestors(&self) -> impl Iterator<Item = &Self> {
        std::iter::successors(Some(self), |f| f.parent.as_deref())
    }

    pub fn affected(&self, events: &Journal) -> bool {
        events.affected(&canonical(self.path()))
    }

    pub fn touched(&self, name: &[u8], events: &Journal) -> bool {
        child_path(&self.path, name)
            .and_then(|p| p.into_string().ok())
            .is_some_and(|path| events.requested(&canonical(&path)))
    }

    pub(super) fn child(self: &Arc<Self>, name: &[u8], rules: &Rules) -> Option<Arc<Self>> {
        let path = child_path(&self.path, name)?;
        let id = files::read(&path, true)?.identity;
        if rules.excluded.contains(&id) || self.ancestors().any(|dir| dir.id == id) {
            return None;
        }
        rules.properties.check(&path, true)?;
        Some(Arc::new(Self {
            path,
            source: self.source,
            id,
            parent: Some(self.clone()),
        }))
    }
}

#[derive(Default)]
pub(super) struct Validation<'a> {
    checked: HashSet<(&'a CStr, Identity)>,
}
impl<'a> Validation<'a> {
    pub fn accepts(&mut self, folder: &'a Folder) -> bool {
        for ancestor in folder.ancestors() {
            let key = (ancestor.path.as_c_str(), ancestor.id);
            if !self.checked.contains(&key) {
                if files::read(key.0, true).is_none_or(|s| s.identity != key.1) {
                    return false;
                }
                self.checked.insert(key);
            }
        }
        true
    }
}

pub(super) struct Rules {
    pub properties: Properties,
    pub excluded: HashSet<Identity>,
}

pub(super) struct Root {
    pub folder: Arc<Folder>,
    pub recursive: bool,
    pub events: Journal,
    pub missing: bool,
}

impl Root {
    pub fn new(
        source: usize,
        path: &str,
        id: Identity,
        recursive: bool,
        masks: Masks,
    ) -> Option<Self> {
        if !path.starts_with('/') || path.ends_with('/') {
            return None;
        }
        let physical = std::fs::canonicalize(path).ok();
        let resolved = physical.as_deref().and_then(Path::to_str).unwrap_or(path);
        let events = Journal::new(&canonical(path), &canonical(resolved), recursive, masks);
        Some(Self {
            folder: Arc::new(Folder {
                source,
                id,
                path: CString::new(path).ok()?,
                parent: None,
            }),
            recursive,
            events,
            missing: false,
        })
    }

    fn descend(&self, relative: &str, rules: &Rules) -> Option<Arc<Folder>> {
        let mut folder = self.folder.clone();
        if relative.is_empty() {
            return Some(folder);
        }
        if !self.recursive {
            return None;
        }
        for part in relative.split('/') {
            folder = folder.child(part.as_bytes(), rules)?;
        }
        Some(folder)
    }

    #[cfg(feature = "offscreen")]
    pub fn resolve(&self, path: &str, rules: &Rules) -> Option<Arc<Folder>> {
        let relative = path.strip_prefix(self.folder.path())?.strip_prefix('/')?;
        if !self.folder.valid() || relative.is_empty() {
            return None;
        }
        self.descend(relative, rules)
    }

    pub fn sample_changes(&self, rules: &Rules, batch: &mut Batch, stop: &impl Fn() -> bool) {
        let mut verified = HashMap::new();
        let mut accessible = None;
        self.events.visit(|item| {
            if stop() || !*accessible.get_or_insert_with(|| self.folder.valid()) {
                return;
            }
            if item.subtree {
                if let Some(dir) = self.descend(&item.path, rules) {
                    batch.walk(dir, rules, true, stop);
                }
                return;
            }
            let (parent, name) = item.path.rsplit_once('/').unwrap_or(("", &item.path));
            let dir = verified
                .entry(parent.to_owned())
                .or_insert_with(|| self.descend(parent, rules));
            let Some(dir) = dir.as_ref() else { return };
            batch.observe(dir, name.as_bytes());
        });
    }
}

/// Compact parent slots are local to each sample. Reuse is safe only if
/// both the path and every ancestor identity match.
#[derive(Default)]
pub(super) struct Batch {
    pub scan: Scan,
    pub folders: Vec<Arc<Folder>>,
    lookup: HashMap<(usize, Identity), usize>,
}
impl Batch {
    /// Only independent grants may be concatenated. Folder offsets are
    /// local to a walk, so rebase every leaf before exposing the batch.
    fn append(&mut self, other: Self) {
        let offset = self.folders.len();
        for (key, index) in other.lookup {
            let old = self.lookup.insert(key, offset + index);
            debug_assert!(old.is_none());
        }
        self.folders.extend(other.folders);
        self.scan.append(other.scan, offset);
    }

    fn walk_roots(
        &mut self,
        roots: &mut [Root],
        rules: &Rules,
        shallow: bool,
        stop: &impl Fn() -> bool,
    ) {
        for root in roots {
            if stop() {
                return;
            }
            root.missing = !self.walk(root.folder.clone(), rules, root.recursive && !shallow, stop);
        }
    }

    /// Parallelize only a cold recursive pass or a large inventory. A
    /// notification, a shallow prime and a small audit stay on the worker.
    /// Merge in grant order even if the last source finishes first. This
    /// preserves the first path chosen for hard links across sources.
    pub fn inventory(
        roots: &mut [Root],
        rules: &Rules,
        shallow: bool,
        reserve: usize,
        stop: &(impl Fn() -> bool + Sync),
    ) -> Self {
        let mut batch = Batch::default();
        batch.scan.reserve(reserve);
        if shallow || roots.len() < 2 || (1..1024).contains(&reserve) || stop() {
            batch.walk_roots(roots, rules, shallow, stop);
            return batch;
        }
        let width = roots.len().div_ceil(3);
        let mut lanes = roots.chunks_mut(width);
        let first = lanes.next().unwrap();
        std::thread::scope(|scope| {
            let mut pending = Vec::with_capacity(2);
            for lane in lanes {
                let exclude = rules.excluded.clone();
                let mut jobs = lane
                    .iter()
                    .map(|r| (r.folder.clone(), r.recursive))
                    .collect::<Vec<_>>();
                let handle = std::thread::Builder::new()
                    .name("QuickAttach inventory".into())
                    .spawn_scoped(scope, move || {
                        objc2::rc::autoreleasepool(|_| {
                            let local = Rules {
                                properties: Properties::new()?,
                                excluded: exclude,
                            };
                            let mut part = Batch::default();
                            part.scan.reserve(reserve / 3);
                            let mut missing = Vec::with_capacity(jobs.len());
                            for (folder, recursive) in jobs.drain(..) {
                                if stop() {
                                    return None;
                                }
                                missing.push(!part.walk(folder, &local, recursive, stop));
                            }
                            Some((part, missing))
                        })
                    });
                pending.push((lane, handle));
            }
            batch.walk_roots(first, rules, false, stop);
            for (lane, handle) in pending {
                let result = handle.ok().and_then(|h| h.join().ok()).flatten();
                if stop() {
                    continue;
                }
                if let Some((part, missing)) = result {
                    for (root, missing) in lane.iter_mut().zip(missing) {
                        root.missing = missing;
                    }
                    batch.append(part);
                } else {
                    // A worker allocation failure must not hide a source.
                    batch.walk_roots(lane, rules, false, stop);
                }
            }
        });
        batch
    }

    pub fn find(&self, folder: &Folder) -> Option<usize> {
        let &slot = self.lookup.get(&(folder.source, folder.id))?;
        (self.folders[slot].as_ref() == folder).then_some(slot)
    }
    pub fn register(&mut self, folder: &Arc<Folder>) -> usize {
        if let Some(i) = self.find(folder) {
            return i;
        }
        let i = self.folders.len();
        self.lookup.insert((folder.source, folder.id), i);
        self.folders.push(folder.clone());
        i
    }
    pub fn absorb(&mut self, src: &Self, leaf: &Leaf) {
        let slot = self.register(&src.folders[leaf.parent]);
        self.scan
            .push(slot, src.scan.name(leaf), leaf.stamp, false, false);
    }
    pub fn stamp(&self, row: &Leaf) -> Option<DiskStamp> {
        let path = child_path(&self.folders[row.parent].path, self.scan.name(row))?;
        files::read(&path, false)
    }
    fn observe(&mut self, folder: &Arc<Folder>, name: &[u8]) {
        let Some(path) = child_path(&folder.path, name) else {
            return;
        };
        if let Some(stamp) = files::read(&path, false) {
            let slot = self.register(folder);
            self.scan.push(slot, name, stamp, false, false);
        }
    }
    pub fn walk(
        &mut self,
        start: Arc<Folder>,
        rules: &Rules,
        recursive: bool,
        stop: &impl Fn() -> bool,
    ) -> bool {
        let mut pending = vec![start.clone()];
        while let Some(folder) = pending.pop() {
            if stop() {
                return false;
            }
            if !folder.valid() {
                if Arc::ptr_eq(&folder, &start) {
                    return false;
                }
                continue;
            }
            let slot = self.register(&folder);
            let offset = self.scan.directories.len();
            if files::enumerate(&mut self.scan, slot, &folder.path, folder.id, stop) {
                if recursive {
                    for leaf in &self.scan.directories[offset..] {
                        if stop() {
                            return false;
                        }
                        if let Some(child) = folder.child(self.scan.name(leaf), rules) {
                            pending.push(child);
                        }
                    }
                }
                self.scan.directories.truncate(offset);
            } else {
                // A volume may not implement the full attribute set. The
                // failed bulk attempt has already rolled back all its pages.
                if stop() {
                    return false;
                }
                let listed = self.fallback(&folder, rules, recursive, &mut pending, stop);
                if !listed && Arc::ptr_eq(&folder, &start) {
                    return false;
                }
            }
        }
        !stop()
    }

    fn fallback(
        &mut self,
        folder: &Arc<Folder>,
        rules: &Rules,
        recursive: bool,
        pending: &mut Vec<Arc<Folder>>,
        stop: &impl Fn() -> bool,
    ) -> bool {
        if !folder.valid() {
            return false;
        }
        let Ok(entries) = std::fs::read_dir(folder.path()) else {
            return false;
        };
        for (i, entry) in entries.enumerate() {
            if i.is_multiple_of(128) && stop() {
                return false;
            }
            let Ok(entry) = entry else {
                continue;
            };
            let name = entry.file_name();
            let bytes = name.as_bytes();
            if !allowed(bytes) || name.to_str().is_none() {
                continue;
            }
            match entry.file_type() {
                Ok(kind) if kind.is_file() => self.observe(folder, bytes),
                Ok(kind) if kind.is_dir() && recursive => {
                    if let Some(child) = folder.child(bytes, rules) {
                        pending.push(child);
                    }
                }
                _ => (),
            }
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fs, os::unix::fs::symlink, path::PathBuf};
    struct Scratch(PathBuf);
    impl Scratch {
        fn new() -> Self {
            let nonce = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            let path = std::env::temp_dir().join(format!("qa-walk-{}-{nonce}", std::process::id()));
            fs::create_dir(&path).unwrap();
            Self(path)
        }
        fn folder(&self) -> Arc<Folder> {
            let path = CString::new(self.0.as_os_str().as_bytes()).unwrap();
            let id = files::read(&path, true).unwrap().identity;
            Arc::new(Folder {
                source: 0,
                id,
                path,
                parent: None,
            })
        }
    }
    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    fn rules() -> Rules {
        Rules {
            properties: Properties::new().unwrap(),
            excluded: HashSet::new(),
        }
    }

    #[test]
    fn independent_grants_preserve_serial_walk_order_and_parent_identity() {
        let root = Scratch::new();
        let mut sources = vec![];
        let mut rules = rules();
        for i in 0..7 {
            let base = root.0.join(format!("Grant {i}"));
            let nested = base.join("A").join("B");
            fs::create_dir_all(&nested).unwrap();
            fs::write(base.join("common.txt"), b"common").unwrap();
            fs::write(nested.join(format!("file {i}.xlsx")), b"nested").unwrap();
            let name = CString::new(base.to_str().unwrap()).unwrap();
            let id = files::read(&name, true).unwrap().identity;
            rules.excluded.insert(id);
            sources.push(
                Root::new(
                    i,
                    base.to_str().unwrap(),
                    id,
                    true,
                    super::super::events::NATIVE,
                )
                .unwrap(),
            );
        }
        fs::remove_dir_all(root.0.join("Grant 3")).unwrap();
        let parallel = Batch::inventory(&mut sources, &rules, false, 0, &|| false);
        assert!(sources[3].missing);
        let serial = Batch::inventory(&mut sources, &rules, false, 12, &|| false);
        assert_eq!(parallel.folders, serial.folders);
        assert_eq!(parallel.scan.files.len(), 12);
        assert_eq!(parallel.scan.files.len(), serial.scan.files.len());
        for (a, b) in parallel.scan.files.iter().zip(serial.scan.files.iter()) {
            assert_eq!(parallel.scan.name(a), serial.scan.name(b));
            assert_eq!(a.stamp, b.stamp);
            assert_eq!(a.parent, b.parent);
            assert_eq!(parallel.find(&serial.folders[b.parent]), Some(a.parent));
        }
        assert!(Batch::inventory(&mut sources, &rules, false, 0, &|| true)
            .folders
            .is_empty());
    }

    #[test]
    fn batch_discovery_matches_individual_stamps_and_rolls_back_on_cancel() {
        let tmp = Scratch::new();
        let names = [
            "预算 2026.xlsx",
            "100% #?报告.pdf",
            "a:b",
            "no-extension",
            "a.💡",
            "café.png",
        ];
        let ignored = [
            "~$预算.xlsx",
            ".hidden",
            "a.CRDOWNLOAD",
            "b.part",
            "c.tmp",
            "i.icloud",
        ];
        for name in names.iter().chain(&ignored) {
            fs::write(tmp.0.join(name), [1, 3, 5]).unwrap();
        }
        fs::create_dir(tmp.0.join("Child")).unwrap();
        symlink(tmp.0.join(names[0]), tmp.0.join("link")).unwrap();
        let parent = tmp.folder();
        let mut batch = Batch::default();
        batch.register(&parent);
        assert!(files::enumerate(
            &mut batch.scan,
            0,
            &parent.path,
            parent.id,
            || false
        ));
        let found: HashSet<_> = batch
            .scan
            .files
            .iter()
            .map(|row| {
                assert_eq!(batch.stamp(row), Some(row.stamp));
                canonical(std::str::from_utf8(batch.scan.name(row)).unwrap())
            })
            .collect();
        assert_eq!(found, names.iter().map(|s| canonical(s)).collect());
        assert_eq!(batch.scan.directories.len(), 1);
        assert_eq!(batch.scan.name(&batch.scan.directories[0]), b"Child");
        assert!(!files::enumerate(
            &mut batch.scan,
            0,
            &parent.path,
            parent.id,
            || true
        ));
        assert_eq!(batch.scan.files.len(), names.len());
        assert_eq!(batch.scan.directories.len(), 1);
    }

    #[test]
    fn verified_capabilities_expire_when_the_root_is_replaced() {
        let tmp = Scratch::new();
        let parent = tmp.folder();
        fs::create_dir(tmp.0.join("Child")).unwrap();
        let child = parent.child(b"Child", &rules()).unwrap();
        let mut validation = Validation::default();
        assert!(validation.accepts(&parent) && validation.accepts(&child));
        let moved = Scratch(tmp.0.with_extension("old"));
        fs::rename(&tmp.0, &moved.0).unwrap();
        fs::create_dir(&tmp.0).unwrap();
        fs::create_dir(tmp.0.join("Child")).unwrap();
        let fresh = tmp.folder();
        let mut next = Validation::default();
        assert!(next.accepts(&fresh));
        assert!(!next.accepts(&child));
        assert!(!files::enumerate(
            &mut Scan::default(),
            0,
            &parent.path,
            parent.id,
            || false
        ));
    }

    #[test]
    fn fast_and_fallback_walk_respect_the_same_scope() {
        let tmp = Scratch::new();
        let root = tmp.folder();
        fs::write(tmp.0.join("report.pdf"), b"report").unwrap();
        for folder in ["Child", "Excluded", "Archive.app", ".private"] {
            fs::create_dir(tmp.0.join(folder)).unwrap();
            fs::write(tmp.0.join(folder).join("sheet.xlsx"), b"sheet").unwrap();
        }
        symlink(&tmp.0, tmp.0.join("Loop")).unwrap();
        let mut rules = rules();
        let excluded = root.child(b"Excluded", &rules).unwrap();
        rules.excluded.insert(excluded.id);
        let mut bulk = Batch::default();
        assert!(bulk.walk(root.clone(), &rules, true, &|| false));
        assert_eq!(bulk.scan.files.len(), 2);
        let mut fallback = Batch::default();
        let mut pending = vec![];
        assert!(fallback.fallback(&root, &rules, true, &mut pending, &|| false));
        assert_eq!(pending.len(), 1);
        assert_eq!(
            pending[0].path(),
            root.child(b"Child", &rules).unwrap().path()
        );
        assert_eq!(fallback.scan.files.len(), 1);
        for name in [b"../escape".as_slice(), b"sub/file", b"a\x00b", b"", b"."] {
            assert!(child_path(&root.path, name).is_none());
        }
    }
}
