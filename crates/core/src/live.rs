//! Live recent-file policy for local, sequential changes.
use crate::{score, Entry, Event};

/// Platform evidence for a changed candidate. Actual locations and names stay
/// with the host. A move does not make an old file into a fresh save.
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Change {
    pub revision: u64,
    pub now: i64,
    pub modified: i64,
    pub size: u64,
    pub observed_at: i64,
    pub observed: u8,
    pub relocated: u8,
    pub temporary: u8,
    pub removed: u8,
}

/// Fixed recent-v2 query for a synchronous, single-writer catalog. Unlike the
/// replay protocol, batches cannot arrive late or be replayed. A removal can
/// retire its state immediately rather than accumulating IDs and tombstones.
#[derive(Default)]
pub struct LiveCatalog {
    entries: std::collections::HashMap<String, (Entry, usize)>,
}

pub struct LivePick<'a> {
    pub slot: usize,
    pub id: &'a str,
    pub revision: u64,
    pub recent: i64,
    pub score: f64,
    pub observed: bool,
    pub pinned: bool,
    pub conflict: Option<&'a str>,
}

impl LiveCatalog {
    pub fn record(&mut self, id: &str, change: Change, group: &str, session: &str) -> bool {
        if change.removed != 0 {
            self.entries.remove(id);
            return true;
        }
        let old = self.entries.get(id).map(|x| &x.0);
        let kind = if change.temporary != 0 {
            "paste"
        } else if change.relocated != 0
            && old.is_some_and(|p| {
                p.file.mtime == change.modified && p.file.size_bytes == change.size
            })
        {
            "moved"
        } else if change.observed == 0 {
            "snapshot"
        } else if old.is_some() {
            "changed"
        } else {
            "added"
        };
        let at = if change.observed != 0 {
            change.observed_at.min(change.now)
        } else {
            change.now
        };
        self.update(Event {
            id: id.to_owned(),
            revision: change.revision,
            at,
            mtime: change.modified,
            size_bytes: change.size,
            kind: kind.to_owned(),
            group: (!group.is_empty()).then(|| group.to_owned()),
            generated_in: (!session.is_empty()).then(|| session.to_owned()),
            ..Event::default()
        })
    }

    pub fn update(&mut self, event: Event) -> bool {
        if event.kind == "removed" {
            self.entries.remove(&event.id);
            return true;
        }
        let prior = self.entries.get(&event.id).map(|x| &x.0);
        let Some(next) = Entry::next(event, prior) else {
            return false;
        };
        self.entries.insert(next.file.id.clone(), (next, 0));
        true
    }

    pub(crate) fn bind(&mut self, id: &str, slot: usize) {
        if let Some(value) = self.entries.get_mut(id) {
            value.1 = slot;
        }
    }
    pub(crate) fn retire(&mut self, id: &str) {
        self.entries.remove(id);
    }

    pub fn recent(&self, session: &str, now: i64, limit: usize) -> Vec<LivePick<'_>> {
        use std::cmp::Reverse;
        let mut groups = std::collections::HashMap::<&str, usize>::new();
        let mut rows = Vec::with_capacity(self.entries.len());
        for (entry, slot) in self.entries.values() {
            let file = &entry.file;
            if file.at > now || file.availability == Some(false) {
                continue;
            }
            if let Some(group) = file.group.as_deref() {
                *groups.entry(group).or_default() += 1;
            }
            let recent = entry.observed.unwrap_or(file.mtime).min(now);
            let key = (
                Reverse(entry.pinned(session)),
                Reverse(recent),
                Reverse(file.mtime.min(now)),
                file.id.as_str(),
            );
            rows.push((key, entry, *slot));
        }
        // Count conflicts before trimming: a namesake just below the limit
        // still affects the visible result. The ID totally orders ties.
        if rows.len() > limit {
            rows.select_nth_unstable_by_key(limit, |r| r.0);
            rows.truncate(limit);
        }
        rows.sort_unstable_by_key(|r| r.0);
        rows.into_iter()
            .map(
                |((Reverse(pinned), Reverse(recent), _, id), entry, slot)| LivePick {
                    slot,
                    id,
                    revision: entry.file.revision,
                    recent,
                    score: score(now, recent),
                    observed: entry.observed.is_some(),
                    pinned,
                    conflict: entry.file.group.as_deref().filter(|g| groups[g] > 1),
                },
            )
            .collect()
    }
}
