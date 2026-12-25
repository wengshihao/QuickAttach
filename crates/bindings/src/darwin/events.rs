//! A bounded, per-grant FSEvents journal. Owned by the serial file queue.
//! A hint can prompt a read, never establish a file's identity or permission.
//! Keep native paths here, outside the portable metadata/ranking engine.
use std::collections::{BTreeMap, BTreeSet};

const LIMIT: usize = 512;

#[derive(Clone, Copy)]
#[repr(C)]
pub struct Masks {
    gap: u32,
    structural: u32,
    directory: u32,
}

#[repr(u8)]
#[derive(PartialEq, Debug)]
pub(super) enum Effect {
    Ignore,
    Read,
    Audit,
}

pub(super) struct Hint {
    // Exact filesystem spelling, independent of the canonical lookup key.
    pub(super) path: String,
    pub(super) subtree: bool,
}

pub struct Journal {
    root: String,
    physical: String,
    recursive: bool,
    masks: Masks,
    hints: BTreeMap<String, Hint>,
    parents: BTreeSet<String>,
    pub(super) structural: bool,
}

impl Journal {
    pub(super) fn new(root: &str, physical: &str, recursive: bool, masks: Masks) -> Self {
        Self {
            root: format!("{root}/"),
            physical: format!("{physical}/"),
            recursive,
            masks,
            hints: BTreeMap::new(),
            parents: BTreeSet::new(),
            structural: false,
        }
    }

    pub(super) fn record(&mut self, path: &str, original: &str, flags: u32) -> Effect {
        if flags & self.masks.gap != 0 {
            return Effect::Audit;
        }
        let subtree = flags & self.masks.directory != 0;
        if subtree && (!self.recursive || flags & self.masks.structural == 0) {
            return Effect::Ignore;
        }
        let Some(rel) = path
            .strip_prefix(&self.physical)
            .or_else(|| path.strip_prefix(&self.root))
        else {
            return Effect::Audit;
        };
        if rel.split('/').any(|s| matches!(s, "" | "." | "..")) {
            return Effect::Audit;
        }
        if !self.recursive && rel.contains('/') {
            return Effect::Ignore;
        }
        let key = format!("{}{rel}", self.root);
        if self.hints.len() >= LIMIT && !self.hints.contains_key(&key) {
            return Effect::Audit;
        }
        // Normalization cannot create path separators. Keep the suffix in its
        // original spelling, even if the bookmark and stream spell the root
        // differently (e.g. /var and /private/var).
        let Some((offset, _)) = original.rmatch_indices('/').nth(rel.matches('/').count()) else {
            return Effect::Audit;
        };
        let suffix = &original[offset + 1..];
        if suffix.split('/').any(|s| matches!(s, "" | "." | "..")) {
            return Effect::Audit;
        }
        let replace = self
            .hints
            .get(&key)
            .is_none_or(|old| !old.subtree || subtree);
        if replace {
            let (parent, _) = key.rsplit_once('/').expect("root includes separator");
            self.parents.insert(parent.to_owned());
            self.structural |= subtree;
            self.hints.insert(
                key,
                Hint {
                    path: suffix.to_owned(),
                    subtree,
                },
            );
        }
        Effect::Read
    }

    fn beneath(&self, folder: &str) -> bool {
        if !self.structural {
            return false;
        }
        let mut current = folder;
        while current.len() >= self.root.len() {
            if self.hints.get(current).is_some_and(|hint| hint.subtree) {
                return true;
            }
            let Some((parent, _)) = current.rsplit_once('/') else {
                break;
            };
            current = parent;
        }
        false
    }

    pub(super) fn requested(&self, path: &str) -> bool {
        self.hints.contains_key(path) || self.beneath(path)
    }

    pub(super) fn visit(&self, mut read: impl FnMut(&Hint)) {
        for (key, hint) in &self.hints {
            // A structural notification already schedules the entire subtree.
            if !key
                .rsplit_once('/')
                .is_some_and(|(parent, _)| self.beneath(parent))
            {
                read(hint);
            }
        }
    }
}

impl Journal {
    pub(super) fn reset(&mut self) {
        self.parents.clear();
        self.hints.clear();
        self.structural = false;
    }
    pub(super) fn affected(&self, path: &str) -> bool {
        self.parents.contains(path) || self.beneath(path)
    }
}

#[cfg(target_os = "macos")]
pub(super) const NATIVE: Masks = Masks {
    gap: 0x01 | 0x02 | 0x04 | 0x20 | 0x40 | 0x80,
    structural: 0x100 | 0x200 | 0x800,
    directory: 0x20000,
};

#[cfg(test)]
mod tests {
    use super::*;
    const GAP: u32 = 1;
    const STRUCTURE: u32 = 2;
    const DIRECTORY: u32 = 4;
    fn journal(recursive: bool) -> Journal {
        Journal::new(
            "/var/a",
            "/private/var/a",
            recursive,
            Masks {
                gap: GAP,
                structural: STRUCTURE,
                directory: DIRECTORY,
            },
        )
    }

    #[test]
    fn moved_folders_cover_descendants_but_never_similarly_named_siblings() {
        let mut log = journal(true);
        for (path, flags) in [
            ("/private/var/a/dir/子.xlsx", 0),
            ("/var/a/dir", STRUCTURE | DIRECTORY),
            ("/var/a/dir", 0),
            ("/var/a/dir2/save.pdf", 0),
            ("/var/a/dir/child", STRUCTURE | DIRECTORY),
        ] {
            assert_eq!(log.record(path, path, flags), Effect::Read);
        }
        assert!(log.requested("/var/a/dir/unlisted.xlsx"));
        assert!(!log.requested("/var/a/dir2/other.pdf"));
        assert!(!log.requested("/var/a/dir2"));
        let mut seen = vec![];
        log.visit(|hint| seen.push((hint.path.clone(), hint.subtree)));
        assert_eq!(
            seen,
            [("dir".into(), true), ("dir2/save.pdf".into(), false)]
        );
    }

    #[test]
    fn spelling_dropped_events_and_scope() {
        let mut log = journal(false);
        assert_eq!(
            log.record("/private/var/a/é", "/private/var/a/e\u{301}", 0),
            Effect::Read
        );
        assert!(log.requested("/var/a/é"));
        log.visit(|hint| assert_eq!(hint.path, "e\u{301}"));
        for (p, flags) in [("/var/a/dir/f", 0), ("/var/a/dir", STRUCTURE | DIRECTORY)] {
            assert_eq!(log.record(p, p, flags), Effect::Ignore);
        }
        for (p, flags) in [
            ("/var/a/file", GAP),
            ("/var/aa/file", 0),
            ("/var/a/../x", 0),
            ("/var/a/", 0),
        ] {
            assert_eq!(log.record(p, p, flags), Effect::Audit);
        }
    }

    #[test]
    fn cap_counts_unique_paths_and_repeated_saves_do_not_overflow_it() {
        let mut log = journal(true);
        for i in 0..LIMIT {
            let path = format!("/var/a/{i}");
            assert_eq!(log.record(&path, &path, 0), Effect::Read);
        }
        assert_eq!(log.record("/var/a/0", "/var/a/0", 0), Effect::Read);
        assert_eq!(log.record("/var/a/x", "/var/a/x", 0), Effect::Audit);
    }
}

// FSEvents.h. Root changes, dropped batches and mounts force a full audit.
// Synthetic journals in the portable tests use independent masks.
