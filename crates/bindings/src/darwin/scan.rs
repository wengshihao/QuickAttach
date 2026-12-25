//! One arena per observation, on the serial library queue. Resolve a native
//! Source once for each directory and materialize native file objects only for
//! finalists, retries and cloud checks. File names never enter the portable core.
use super::{decode, Entry};

use quick_core::index::Identity;

#[derive(Default, Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub struct DiskStamp {
    pub(super) identity: Identity,
    pub(super) modified: i64,
    pub(super) size: i64,
    pub(super) changed: i64,
    pub(super) modified_ns: u32,
    pub(super) changed_ns: u32,
}

pub(super) fn nanos(value: i64) -> Option<u32> {
    (0..1_000_000_000).contains(&value).then_some(value as u32)
}

impl DiskStamp {
    fn from_bulk(entry: &Entry) -> Option<Self> {
        let modified_ns = nanos(entry.modified_ns)?;
        Some(Self {
            identity: Identity {
                device: entry.device,
                inode: entry.inode,
                birth: entry.birth,
                birth_ns: nanos(entry.birth_ns)?,
            },
            modified: entry
                .modified
                .checked_mul(1000)?
                .checked_add(i64::from(modified_ns / 1_000_000))?,
            size: entry.size,
            changed: entry.changed,
            changed_ns: nanos(entry.changed_ns)?,
            modified_ns,
        })
    }
}

#[derive(Clone, Copy)]
pub(super) struct Leaf {
    start: usize,
    length: usize,
    pub(super) parent: usize,
    pub(super) stamp: DiskStamp,
    pub(super) carried: bool,
}

#[derive(Default)]
pub struct Scan {
    names: Vec<u8>,
    pub(super) files: Vec<Leaf>,
    pub(super) directories: Vec<Leaf>,
    // Keep this allocation across all directories, including empty ones.
    buffer: Vec<u64>,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Attributes {
    pub(super) common: u32,
    pub(super) length: u32,
    pub(super) excluded: u32,
    pub(super) read_mask: u32,
}

pub(super) fn allowed(name: &[u8]) -> bool {
    if name.is_empty() || name.starts_with(b".") || name.starts_with(b"~$") {
        return false;
    }
    let Some(dot) = name.iter().rposition(|b| *b == b'.') else {
        return true;
    };
    let ext = &name[dot + 1..];
    let ignore: &[&[u8]] = &[
        b"crdownload",
        b"download",
        b"part",
        b"partial",
        b"tmp",
        b"opdownload",
        b"filepart",
        b"icloud",
    ];
    !ignore.iter().any(|suffix| ext.eq_ignore_ascii_case(suffix))
}

impl Scan {
    pub(super) fn append(&mut self, mut other: Self, base: usize) {
        debug_assert!(other.directories.is_empty());
        let offset = self.names.len();
        for file in &mut other.files {
            file.parent += base;
            file.start += offset;
        }
        self.names.append(&mut other.names);
        self.files.append(&mut other.files);
    }
    pub(super) fn reserve(&mut self, count: usize) {
        let capacity = count.min(131072);
        self.names.reserve(capacity * 24);
        self.files.reserve(capacity);
    }

    pub(super) fn name(&self, leaf: &Leaf) -> &[u8] {
        &self.names[leaf.start..leaf.start + leaf.length]
    }

    pub(super) fn push(
        &mut self,
        parent: usize,
        name: &[u8],
        stamp: DiskStamp,
        carried: bool,
        folder: bool,
    ) {
        let leaf = Leaf {
            start: self.names.len(),
            length: name.len(),
            parent,
            stamp,
            carried,
        };
        self.names.extend_from_slice(name);
        if folder {
            self.directories.push(leaf);
        } else {
            self.files.push(leaf);
        }
    }

    /// The reader owns an already identity-checked descriptor. Roll back the
    /// entire directory on a partial read, unsupported attributes or cancellation.
    pub(super) fn folder(
        &mut self,
        parent: usize,
        attrs: Attributes,
        mut read: impl FnMut(&mut [u8]) -> isize,
    ) -> bool {
        let checkpoint = (self.names.len(), self.files.len(), self.directories.len());
        let mut storage = std::mem::take(&mut self.buffer);
        storage.resize(8192, 0);
        // getattrlistbulk needs aligned storage, and only writes plain bytes.
        let buffer = unsafe {
            std::slice::from_raw_parts_mut(storage.as_mut_ptr().cast::<u8>(), storage.len() * 8)
        };
        let success = loop {
            let count = read(buffer);
            if count == 0 {
                break true;
            }
            if count < 0 || count as usize > buffer.len() / 108 {
                break false;
            }
            let mut valid = true;
            let decoded = decode(
                buffer,
                count as usize,
                attrs.common,
                attrs.length,
                attrs.excluded,
                attrs.read_mask,
                |entry| {
                    let name = &buffer[entry.name_offset..entry.name_offset + entry.name_length];
                    if !allowed(name) {
                        return;
                    }
                    if let Some(stamp) = DiskStamp::from_bulk(&entry) {
                        self.push(parent, name, stamp, false, entry.directory != 0)
                    } else {
                        valid = false;
                    }
                },
            );
            if !valid || decoded.is_none() {
                break false;
            }
        };
        self.buffer = storage;
        if !success {
            self.names.truncate(checkpoint.0);
            self.files.truncate(checkpoint.1);
            self.directories.truncate(checkpoint.2);
        }
        success
    }

    pub(super) fn same_version(
        &self,
        row: &Leaf,
        before: &Self,
        prior: usize,
        previous: Option<usize>,
    ) -> bool {
        let old = &before.files[prior];
        previous == Some(old.parent) && old.stamp == row.stamp && before.name(old) == self.name(row)
    }
}

#[cfg(test)]
mod tests {
    use super::super::tests::packet;
    use super::*;

    const ATTRS: Attributes = Attributes {
        common: 12,
        length: 7,
        excluded: 1,
        read_mask: 4,
    };

    #[test]
    fn a_failed_page_rolls_back_the_entire_folder_only() {
        let mut scan = Scan::default();
        scan.push(0, b"prev.pdf", DiskStamp::default(), false, false);
        let name = "报价.xlsx".as_bytes();
        let page = [
            packet(name, 1),
            packet(b"sub", 2),
            packet(b"~$lock.xlsx", 1),
        ]
        .concat();
        for malformed in [None, Some(packet(&[0xff, 0xff], 1)), Some(vec![0; 128])] {
            let mut first = true;
            let ok = scan.folder(1, ATTRS, |buf| {
                if std::mem::take(&mut first) {
                    buf[..page.len()].copy_from_slice(&page);
                    return 3;
                }
                if let Some(bad) = &malformed {
                    buf[..bad.len()].copy_from_slice(bad);
                    return 1;
                }
                -1
            });
            assert!(!ok);
            assert_eq!(scan.names, b"prev.pdf");
            assert_eq!(scan.files.len(), 1);
            assert!(scan.directories.is_empty());
        }
        let mut first = true;
        assert!(scan.folder(2, ATTRS, |buf| {
            if !std::mem::take(&mut first) {
                return 0;
            }
            buf[..page.len()].copy_from_slice(&page);
            3
        }));
        assert_eq!(scan.files.len(), 2);
        assert_eq!(scan.files[1].parent, 2);
        assert_eq!(scan.name(&scan.files[1]), name);
        assert_eq!(scan.name(&scan.directories[0]), b"sub");
    }

    #[test]
    fn stability_requires_exact_name_parent_and_submillisecond_version() {
        let mut old = Scan::default();
        old.push(3, b"x.pdf", DiskStamp::default(), false, false);
        let mut new = Scan::default();
        for (name, nanos, expected) in [
            (b"x.pdf", 0, true),
            (b"X.pdf", 0, false),
            (b"x.pdf", 1, false),
        ] {
            let stamp = DiskStamp {
                modified_ns: nanos,
                ..Default::default()
            };
            new.push(0, name, stamp, false, false);
            assert_eq!(
                new.same_version(new.files.last().unwrap(), &old, 0, Some(3)),
                expected
            );
        }
        assert!(!new.same_version(&new.files[0], &old, 0, None));
    }
}
