//! macOS-only adapter. Darwin's packed getattrlistbulk records are not
//! aligned C structs. Parse one bounded slice at a time. Never let a name
//! point into a different record or return partial results on malformed input.

#[repr(C)]
#[derive(Clone, Copy, Default, Debug)]
pub struct Entry {
    name_offset: usize,
    name_length: usize,
    inode: u64,
    birth: i64,
    birth_ns: i64,
    modified: i64,
    modified_ns: i64,
    changed: i64,
    changed_ns: i64,
    size: i64,
    device: i32,
    directory: u32,
}

struct Fields<'a>(&'a [u8]);
impl Fields<'_> {
    fn take<const N: usize>(&mut self) -> Option<[u8; N]> {
        let value = self.0.get(..N)?.try_into().ok()?;
        self.0 = &self.0[N..];
        Some(value)
    }
    fn word(&mut self) -> Option<u32> {
        Some(u32::from_ne_bytes(self.take()?))
    }
    fn long(&mut self) -> Option<i64> {
        Some(i64::from_ne_bytes(self.take()?))
    }
}

fn decode(
    bytes: &[u8],
    count: usize,
    common: u32,
    length: u32,
    excluded: u32,
    read: u32,
    mut append: impl FnMut(Entry),
) -> Option<()> {
    let mut offset = 0;
    for _ in 0..count {
        let tail = bytes.get(offset..)?;
        let size = Fields(tail).word()? as usize;
        let record = tail.get(..size)?;
        let base = offset;
        offset += size;
        let mut r = Fields(record.get(4..)?);
        // attribute_set_t followed by ATTR_CMN_ERROR.
        if r.word()? != common {
            return None;
        }
        r.take::<8>()?;
        let file = r.word()?;
        r.take::<4>()?;
        if r.word()? != 0 {
            return None;
        }
        let reference = size - r.0.len();
        let relative = i32::from_ne_bytes(r.take()?);
        let len = r.word()? as usize;
        let device = i32::from_ne_bytes(r.take()?);
        let kind = r.word()?;
        let mut entry = Entry {
            device,
            directory: (kind == 2) as u32,
            birth: r.long()?,
            birth_ns: r.long()?,
            modified: r.long()?,
            modified_ns: r.long()?,
            changed: r.long()?,
            changed_ns: r.long()?,
            ..Default::default()
        };
        let flags = r.word()?;
        let access = r.word()?;
        entry.inode = u64::from_ne_bytes(r.take()?);
        // VREG or VDIR only. The host still checks actual child capabilities.
        if !matches!(kind, 1 | 2) || flags & excluded != 0 || access & read == 0 {
            continue;
        }
        if kind == 1 {
            if file != length {
                return None;
            }
            entry.size = r.long()?;
        }
        let begin = reference.checked_add_signed(relative as isize)?;
        if begin < size - r.0.len() || len < 2 {
            return None;
        }
        let raw = record
            .get(begin..begin.checked_add(len)?)?
            .strip_suffix(&[0])?;
        if raw.starts_with(b".") {
            continue;
        }
        if raw.contains(&0) || raw.contains(&b'/') {
            return None;
        }
        std::str::from_utf8(raw).ok()?;
        entry.name_offset = base + begin;
        entry.name_length = raw.len();
        append(entry);
    }
    Some(())
}

mod accessibility;
#[cfg(target_os = "macos")]
mod preferences;
#[cfg(target_os = "macos")]
pub use preferences::{needs_setup, suggestion_scope};
#[cfg(target_os = "macos")]
pub(crate) mod dialog;
mod events;
#[cfg(target_os = "macos")]
mod files;
#[cfg(target_os = "macos")]
mod graphics;
#[cfg(target_os = "macos")]
mod properties;
mod scan;
#[cfg(target_os = "macos")]
mod tree;
#[cfg(target_os = "macos")]
mod workspace;

#[cfg(test)]
mod tests {
    use super::*;
    pub(super) fn packet(name: &[u8], kind: u32) -> Vec<u8> {
        let offset = if kind == 1 { 116 } else { 108 };
        let mut b = vec![0; offset];
        b.extend_from_slice(name);
        b.push(0);
        let n = b.len() as u32;
        for (i, v) in [
            (0, n),
            (4, 12),
            (16, 7),
            (28, offset as u32 - 28),
            (32, name.len() as u32 + 1),
            (40, kind),
            (96, 4),
        ] {
            b[i..i + 4].copy_from_slice(&v.to_ne_bytes());
        }
        b
    }
    #[test]
    fn directory_and_unicode_file_and_filtered_rows() {
        let data = [
            packet(b"dir", 2),
            packet(b".hidden", 1),
            packet(b"link", 5),
            packet("报价 单.pdf".as_bytes(), 1),
        ]
        .concat();
        let mut items = Vec::new();
        decode(&data, 4, 12, 7, 1, 4, |e| items.push(e)).unwrap();
        assert_eq!(items.len(), 2);
        assert_eq!((items[0].directory, items[1].directory), (1, 0));
        let e = items[1];
        assert_eq!(
            &data[e.name_offset..][..e.name_length],
            "报价 单.pdf".as_bytes()
        );
    }
    #[test]
    fn no_partial_truncated_or_cross_record_names() {
        let valid = packet(b"safe", 1);
        let test = |row: &[u8]| decode(row, 1, 12, 7, 1, 4, |_| {}).is_some();
        for n in 0..valid.len() {
            assert!(!test(&valid[..n]));
        }
        for name in [b"a/b".as_slice(), b"a\0b", b""] {
            assert!(!test(&packet(name, 1)))
        }
        for field in [0, 4, 16, 24, 28, 32] {
            let mut damaged = [valid.clone(), valid.clone()].concat();
            damaged[field..field + 4].copy_from_slice(&u32::MAX.to_ne_bytes());
            assert!(!test(&damaged));
        }
    }
}

#[cfg(target_os = "macos")]
mod appearance;
#[cfg(target_os = "macos")]
mod drag;
#[cfg(target_os = "macos")]
mod release;

#[cfg(target_os = "macos")]
mod keys;

#[cfg(target_os = "macos")]
mod images;

#[cfg(target_os = "macos")]
mod scrollbar;

#[cfg(all(target_os = "macos", feature = "view-check"))]
pub use dialog::run_view_check;

#[cfg(target_os = "macos")]
mod interface;

#[cfg(target_os = "macos")]
pub use {appearance::status_icon, interface::local, keys::HotKey};

#[cfg(all(target_os = "macos", feature = "fixtures"))]
pub use graphics::fixture_report;
