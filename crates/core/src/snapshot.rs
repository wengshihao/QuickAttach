//! Host-neutral identity ledger. The adapter may share immutable prefixes
//! and suffixes with the preceding frame. IDs resolve to the first occurrence.
//! No borrowed pointers or native file handles are retained.
use crate::{
    index::{Identity, RECENT_LIMIT},
    Change, LiveCatalog, LivePick,
};
use std::collections::HashMap;

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct Metadata {
    pub modified: i64,
    pub size: u64,
    pub observed_at: i64,
    pub family: u64,
    pub session: u64,
    pub observed: u8,
    pub relocated: u8,
    pub temporary: u8,
    pub unchanged: u8,
}
struct Binding {
    key: String,
    slot: usize,
    seen: u64,
}

#[derive(Default)]
pub struct Snapshot {
    live: LiveCatalog,
    rows: Vec<Identity>,
    bindings: HashMap<Identity, Binding>,
    revision: u64,
}

pub struct Edit<'a> {
    pub start: usize,
    pub end: usize,
    pub replacement: &'a [Identity],
}

impl Snapshot {
    /// Swapping any middle segment must not delete a file that also occurs
    /// outside the segment. The one-row fast path is valid only for a unique
    /// old frame and a noncolliding new identity.
    pub fn apply(
        &mut self,
        edit: Edit<'_>,
        now: i64,
        mut describe: impl FnMut(usize, Option<usize>) -> Metadata,
    ) -> bool {
        if edit.start > edit.end || edit.end > self.rows.len() {
            return false;
        }
        self.revision = self.revision.wrapping_add(1);
        if edit.start == edit.end && edit.replacement.is_empty() {
            return true;
        }
        if edit.end - edit.start == 1
            && edit.replacement.len() == 1
            && self.rows.len() == self.bindings.len()
        {
            let old = self.rows[edit.start];
            let id = edit.replacement[0];
            if old == id || !self.bindings.contains_key(&id) {
                if old != id {
                    if let Some(gone) = self.bindings.remove(&old) {
                        self.live.retire(&gone.key);
                    }
                }
                self.rows[edit.start] = id;
                return self.upsert(edit.start, now, &mut describe);
            }
        }
        self.rows
            .splice(edit.start..edit.end, edit.replacement.iter().copied());
        for i in 0..self.rows.len() {
            if !self.upsert(i, now, &mut describe) {
                return false;
            }
        }
        self.bindings.retain(|_, record| {
            if record.seen == self.revision {
                return true;
            }
            self.live.retire(&record.key);
            false
        });
        true
    }
    fn upsert(
        &mut self,
        i: usize,
        now: i64,
        describe: &mut impl FnMut(usize, Option<usize>) -> Metadata,
    ) -> bool {
        let id = self.rows[i];
        let binding = self.bindings.entry(id).or_insert_with(|| Binding {
            key: id.protocol_key(),
            slot: i,
            seen: 0,
        });
        if binding.seen == self.revision {
            return true;
        }
        let previous = (binding.seen != 0).then_some(binding.slot);
        let info = describe(i, previous);
        if info.unchanged == 0 {
            let change = Change {
                revision: self.revision,
                now,
                modified: info.modified,
                size: info.size,
                observed_at: info.observed_at,
                observed: info.observed,
                relocated: info.relocated,
                temporary: info.temporary,
                removed: 0,
            };
            let opaque = |n: u64| if n == 0 { String::new() } else { n.to_string() };
            if !self.live.record(
                &binding.key,
                change,
                &opaque(info.family),
                &opaque(info.session),
            ) {
                return false;
            }
        } else if previous.is_none() {
            return false;
        }
        binding.seen = self.revision;
        binding.slot = i;
        self.live.bind(&binding.key, i);
        true
    }
    pub fn picks(&self, session: u64, now: i64) -> Vec<LivePick<'_>> {
        let session = if session == 0 {
            String::new()
        } else {
            session.to_string()
        };
        self.live.recent(&session, now, RECENT_LIMIT)
    }
}
