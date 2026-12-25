//! Project the accepted disk rows directly into the portable snapshot.
//! A single immutable document can survive reordering, a sparse event and
//! several publications. No host lookups or URL creation while sorting.
use super::{DiskStamp, Published};
use crate::darwin::{
    files,
    properties::Properties,
    tree::{child_path, Folder},
};
use objc2::rc::Retained;
use objc2_foundation::{NSRange, NSRegularExpression, NSString};
use objc2_uniform_type_identifiers::{UTType, UTTypePDF};
use quick_core::{
    index::Identity,
    snapshot::{Edit, Metadata, Ranked, Snapshot},
};
use std::{collections::HashMap, rc::Rc, sync::Arc};

#[derive(PartialEq, Eq)]
pub(super) struct Document {
    pub name: Box<[u8]>,
    pub stamp: DiskStamp,
    pub folder: Arc<Folder>,
    pub cloud: bool,
    pub session: u64,
    pub observed: Option<i64>,
}
impl Document {
    fn valid(&self, props: &Properties) -> bool {
        self.folder.valid()
            && child_path(&self.folder.path, &self.name).is_some_and(|path| {
                files::read(&path, false) == Some(self.stamp) && props.check(&path, false).is_some()
            })
    }
    fn same_path(&self, old: &Self) -> bool {
        self.name == old.name && self.folder.path == old.folder.path
    }
}

struct Families {
    suffix: Retained<NSRegularExpression>,
    types: HashMap<String, bool>,
    groups: HashMap<String, u64>,
}
impl Default for Families {
    fn default() -> Self {
        Self {
            suffix: NSRegularExpression::regularExpressionWithPattern_options_error(
                &NSString::from_str(r"(?i)(\s*\(\d+\)|[ _-]+(copy|副本)( \d+)?)$"),
                objc2_foundation::NSRegularExpressionOptions::empty(),
            )
            .expect("constant copy suffix"),
            types: HashMap::new(),
            groups: HashMap::new(),
        }
    }
}
impl Families {
    fn group(&mut self, name: &[u8]) -> u64 {
        let Some((stem, ext)) = std::str::from_utf8(name)
            .ok()
            .and_then(|s| s.rsplit_once('.'))
        else {
            return 0;
        };
        let is_pdf = self
            .types
            .entry(ext.to_lowercase())
            .or_insert_with_key(|ext| {
                UTType::typeWithFilenameExtension(&NSString::from_str(ext))
                    .is_some_and(|t| !t.isDynamic() && t.conformsToType(unsafe { UTTypePDF }))
            });
        if !*is_pdf {
            return 0;
        }
        let base = NSString::from_str(stem).lowercaseString();
        let key = self
            .suffix
            .stringByReplacingMatchesInString_options_range_withTemplate(
                &base,
                objc2_foundation::NSMatchingOptions::empty(),
                NSRange::new(0, base.length()),
                &NSString::from_str(""),
            )
            .to_string();
        let next = self.groups.len() as u64 + 1;
        *self.groups.entry(key).or_insert(next)
    }
}
#[derive(Default)]
pub(super) struct Catalog {
    disk: Vec<Rc<Document>>,
    pastes: Vec<Rc<Document>>,
    families: Families,
    pub frame: Vec<Rc<Document>>,
}
impl Catalog {
    pub fn scanned(&mut self, publication: &Published) {
        let rows = &publication.rows;
        self.disk = rows
            .scan
            .files
            .iter()
            .zip(&publication.metadata)
            .map(|(row, meta)| {
                if let Some(previous) = meta.previous.and_then(|i| self.disk.get(i)) {
                    return previous.clone();
                }
                Rc::new(Document {
                    name: rows.scan.name(row).into(),
                    stamp: row.stamp,
                    folder: rows.folders[row.parent].clone(),
                    cloud: meta.cloud,
                    session: 0,
                    observed: meta.observed,
                })
            })
            .collect()
    }
    pub fn remove(&mut self, id: Identity) {
        self.pastes.retain(|item| item.stamp.identity != id);
    }
    pub fn add(&mut self, file: Document) {
        self.remove(file.stamp.identity);
        self.pastes.push(Rc::new(file));
    }
    pub fn publish<'a>(
        &mut self,
        snapshot: &'a mut Snapshot,
        properties: &Properties,
        session: u64,
        now: i64,
    ) -> Option<&'a [Ranked]> {
        self.pastes.retain(|f| f.valid(properties));
        let old = &self.frame;
        let len = self.disk.len() + self.pastes.len();
        let incoming = |i: usize| {
            self.disk
                .get(i)
                .unwrap_or_else(|| &self.pastes[i - self.disk.len()])
        };
        let mut start = 0;
        let (mut end, mut stop) = (old.len(), len);
        while start < end.min(stop) && Rc::ptr_eq(&old[start], incoming(start)) {
            start += 1;
        }
        while end > start && stop > start && Rc::ptr_eq(&old[end - 1], incoming(stop - 1)) {
            end -= 1;
            stop -= 1;
        }
        let ids: Vec<_> = (start..stop).map(|i| incoming(i).stamp.identity).collect();
        let groups = &mut self.families;
        let ok = snapshot.apply(
            Edit {
                start,
                end,
                replacement: &ids,
            },
            now,
            |i, previous| {
                let f = incoming(i);
                let prior = previous.and_then(|idx| old.get(idx));
                if prior.is_some_and(|p| {
                    Rc::ptr_eq(p, f)
                        || (p.stamp == f.stamp && p.folder == f.folder && p.name == f.name)
                }) {
                    return Metadata {
                        unchanged: 1,
                        ..Default::default()
                    };
                }
                Metadata {
                    modified: f.stamp.modified,
                    size: f.stamp.size.max(0) as u64,
                    observed_at: f.observed.unwrap_or_default(),
                    observed: f.observed.is_some().into(),
                    family: groups.group(&f.name),
                    session: f.session,
                    temporary: (f.folder.source == usize::MAX).into(),
                    relocated: prior.is_some_and(|p| !f.same_path(p)).into(),
                    unchanged: 0,
                }
            },
        );
        if !ok {
            self.frame.clear();
            *snapshot = Snapshot::default();
            return None;
        }
        if end != start || stop != start {
            self.frame
                .splice(start..end, (start..stop).map(|i| incoming(i).clone()));
        }
        Some(snapshot.publish(session, now))
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn copy_suffix_is_anchored_and_preserves_unicode() {
        objc2::rc::autoreleasepool(|_| {
            let mut groups = Families::default();
            let id = groups.group("报价😀.pdf".as_bytes());
            assert_ne!(id, 0);
            for name in ["报价😀-COPY 2.PDF", "报价😀 副本.pdf", "报价😀 (3).pdf"] {
                assert_eq!(groups.group(name.as_bytes()), id)
            }
            assert_ne!(groups.group("报价😀 (3) final.pdf".as_bytes()), id);
            assert_eq!(groups.group(b"report.xlsx"), 0);
        });
    }

    fn file(id: u64, source: usize, name: &str, observed: Option<i64>) -> Rc<Document> {
        let id_of = |inode| Identity {
            inode,
            ..Default::default()
        };
        Rc::new(Document {
            name: name.as_bytes().into(),
            stamp: DiskStamp {
                identity: id_of(id),
                modified: 1000 - id as i64,
                size: 1,
                ..Default::default()
            },
            folder: Arc::new(Folder {
                source,
                id: id_of(200 + source as u64),
                path: std::ffi::CString::new(format!("/test/{source}")).unwrap(),
                parent: None,
            }),
            cloud: false,
            session: 0,
            observed,
        })
    }

    #[derive(Default)]
    struct Fixture {
        catalog: Catalog,
        state: Snapshot,
    }
    impl Fixture {
        fn edit(&mut self, files: &[&Rc<Document>], now: i64) -> Vec<Ranked> {
            self.catalog.disk = files.iter().copied().cloned().collect();
            self.catalog
                .publish(&mut self.state, &Properties::new().unwrap(), 0, now)
                .unwrap()
                .to_vec()
        }
    }
    #[test]
    fn edits_preserve_revision_group_and_observation_only_for_the_same_file() {
        objc2::rc::autoreleasepool(|_| {
            let a = file(1, 0, "文档.pdf", None);
            let b = file(2, 0, "文档 (2).pdf", None);
            let c = file(3, 0, "Budget.xlsx", Some(2000));
            let d = file(4, 0, "Export.xlsx", Some(2001));
            let mut live = Fixture::default();
            let first = live.edit(&[&a, &b, &c], 2000);
            assert_eq!(first[0].slot, 2);
            let group = first[1].conflict;
            assert_ne!(group, 0);
            assert_eq!(first[2].conflict, group);
            let updated = live.edit(&[&a, &d, &c], 2001);
            assert_eq!(
                updated.iter().map(|p| p.slot).collect::<Vec<_>>(),
                [1, 2, 0]
            );
            assert!(updated.iter().all(|p| p.conflict == 0));
            let duplicate = live.edit(&[&a, &a, &c], 2002);
            assert_eq!(duplicate.iter().map(|p| p.slot).collect::<Vec<_>>(), [2, 0]);
            let reordered = live.edit(&[&c, &b, &a], 2003);
            assert_eq!(reordered[0].revision, 1);
            assert_eq!(reordered[2].conflict, group);
            assert!(live.edit(&[&c, &b, &a], 1999).is_empty());
            let moved = file(3, 0, "Renamed.xlsx", None);
            let pick = live.edit(&[&moved, &a], 2004)[0];
            assert_eq!((pick.slot, pick.recent), (0, 2000));
            assert!(live.edit(&[], 2005).is_empty());
            assert_eq!(live.edit(&[&moved], 2006)[0].observed, 0);
        });
    }
    #[test]
    fn overlapping_sources_do_not_turn_backfill_into_an_event() {
        objc2::rc::autoreleasepool(|_| {
            let a = file(1, 0, "报价 单.pdf", None);
            let b = file(2, 0, "D01.xlsx", None);
            let c = file(3, 1, "报价 单.pdf", Some(2000));
            let d = file(4, 1, "蓝色 图片.png", Some(2000));
            let mut live = Fixture::default();
            live.edit(&[&a, &b], 1999);
            let after = live.edit(&[&a, &b, &a, &b, &c, &d], 2000);
            assert_eq!(after.len(), 4);
            assert_eq!(after[0].slot, 4);
            assert_eq!(after.iter().filter(|p| p.conflict != 0).count(), 2);
            let backfill = file(3, 1, "报价 单.pdf", None);
            let single = Fixture::default().edit(&[&backfill, &d], 2000);
            assert_eq!((single[0].slot, single[1].observed), (1, 0));
            let last = file(4, 1, "蓝色 图片.png", None);
            let replayed = Fixture::default().edit(&[&a, &b, &backfill, &last], 2001);
            assert_eq!(replayed[0].slot, 0);
            assert!(replayed.iter().all(|p| p.observed == 0));
        });
    }
}
