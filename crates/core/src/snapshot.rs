//! Host-neutral identity ledger. The adapter may share immutable prefixes
//! and suffixes with the preceding frame. IDs resolve to the first occurrence.
//! No borrowed pointers or native file handles are retained.
use crate::{
    index::{Identity, RECENT_LIMIT},
    score, LivePick,
};
use std::{
    cmp::{Ordering, Reverse},
    collections::HashMap,
    sync::OnceLock,
};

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
/// No protocol strings or event clones are needed in the publication path.
/// Lazily form lexical IDs only for the compatibility view.
struct Binding {
    identity: Identity,
    key: OnceLock<String>,
    family_key: OnceLock<String>,
    slot: usize,
    seen: u64,
    revision: u64,
    at: i64,
    observed: Option<i64>,
    info: Metadata,
}

impl Binding {
    fn new(identity: Identity) -> Self {
        Self {
            identity,
            key: OnceLock::new(),
            family_key: OnceLock::new(),
            slot: 0,
            seen: 0,
            revision: 0,
            at: 0,
            observed: None,
            info: Metadata::default(),
        }
    }

    fn key(&self) -> &str {
        self.key.get_or_init(|| self.identity.protocol_key())
    }

    fn change(&mut self, info: Metadata, revision: u64, now: i64) {
        self.at = if info.observed != 0 {
            info.observed_at.min(now)
        } else {
            now
        };
        let moved = self.seen != 0
            && info.relocated != 0
            && self.info.modified == info.modified
            && self.info.size == info.size;
        self.observed = if info.temporary != 0 {
            Some(self.at)
        } else if moved {
            self.observed
        } else {
            (info.observed != 0).then_some(self.at)
        };
        if self.info.family != info.family {
            self.family_key.take();
        }
        self.info = info;
        self.revision = revision;
    }
}

#[repr(C)]
#[derive(Debug, Copy, Clone, Default, PartialEq)]
pub struct Ranked {
    pub slot: usize,
    pub revision: u64,
    pub recent: i64,
    pub score: f64,
    pub conflict: u64,
    pub observed: u8,
    pub pinned: u8,
}

struct Order<'a> {
    binding: &'a Binding,
    pinned: bool,
    recent: i64,
    modified: i64,
}

impl Order<'_> {
    fn cmp(&self, rhs: &Self) -> Ordering {
        let key = |r: &Self| (Reverse(r.pinned), Reverse(r.recent), Reverse(r.modified));
        key(self)
            .cmp(&key(rhs))
            .then_with(|| self.binding.identity.protocol_cmp(rhs.binding.identity))
    }
}

#[derive(Default)]
struct Ranking {
    picks: Vec<Ranked>,
    session: Option<u64>,
    // Below this point a clock correction, future-dated file or unseen
    // event can change eligibility, tie order or group membership.
    stable_from: i64,
}

#[derive(Default)]
pub struct Snapshot {
    rows: Vec<Identity>,
    bindings: HashMap<Identity, Binding>,
    revision: u64,
    cache: Option<Ranking>,
    transient: Vec<Ranked>,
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
        self.cache = None;
        if edit.end - edit.start == 1
            && edit.replacement.len() == 1
            && self.rows.len() == self.bindings.len()
        {
            let old = self.rows[edit.start];
            let id = edit.replacement[0];
            if old == id || !self.bindings.contains_key(&id) {
                if old != id {
                    self.bindings.remove(&old);
                }
                self.rows[edit.start] = id;
                return self.upsert(edit.start, now, &mut describe);
            }
        }
        self.bindings
            .reserve(edit.replacement.len().saturating_sub(edit.end - edit.start));
        self.rows
            .splice(edit.start..edit.end, edit.replacement.iter().copied());
        for i in 0..self.rows.len() {
            if !self.upsert(i, now, &mut describe) {
                return false;
            }
        }
        self.bindings
            .retain(|_, record| record.seen == self.revision);
        true
    }
    fn upsert(
        &mut self,
        i: usize,
        now: i64,
        describe: &mut impl FnMut(usize, Option<usize>) -> Metadata,
    ) -> bool {
        let id = self.rows[i];
        let binding = self.bindings.entry(id).or_insert_with(|| Binding::new(id));
        if binding.seen == self.revision {
            return true;
        }
        let previous = (binding.seen != 0).then_some(binding.slot);
        let info = describe(i, previous);
        if info.unchanged == 0 {
            binding.change(info, self.revision, now);
        } else if previous.is_none() {
            return false;
        }
        binding.seen = self.revision;
        binding.slot = i;
        true
    }

    fn rank(&self, session: u64, now: i64) -> Ranking {
        let mut result = Ranking {
            stable_from: i64::MIN,
            ..Ranking::default()
        };
        let mut rows = Vec::with_capacity(self.bindings.len());
        let mut groups = HashMap::<u64, usize>::new();
        for binding in self.bindings.values() {
            let file = binding.info;
            result.stable_from = result
                .stable_from
                .max(binding.at)
                .max(file.modified)
                .max(binding.observed.unwrap_or(i64::MIN));
            if file.temporary != 0 && file.session != 0 {
                result.session = Some(session);
            }
            if binding.at > now {
                continue;
            }
            if file.family != 0 {
                *groups.entry(file.family).or_default() += 1;
            }
            rows.push(Order {
                binding,
                pinned: file.temporary != 0 && session != 0 && session == file.session,
                recent: binding.observed.unwrap_or(file.modified).min(now),
                modified: file.modified.min(now),
            });
        }
        if rows.len() > RECENT_LIMIT {
            rows.select_nth_unstable_by(RECENT_LIMIT, Order::cmp);
            rows.truncate(RECENT_LIMIT);
        }
        rows.sort_unstable_by(Order::cmp);
        result.picks = rows
            .into_iter()
            .map(|row| {
                let b = row.binding;
                let group = b.info.family;
                Ranked {
                    slot: b.slot,
                    revision: b.revision,
                    recent: row.recent,
                    score: score(now, row.recent),
                    conflict: if group != 0 && groups[&group] > 1 {
                        group
                    } else {
                        0
                    },
                    observed: b.observed.is_some() as u8,
                    pinned: row.pinned as u8,
                }
            })
            .collect();
        result
    }

    /// Only the score decays between two eligible, unchanged publications.
    /// Do not cache results while files are hidden by clock rollback.
    pub fn publish(&mut self, session: u64, now: i64) -> &[Ranked] {
        if self
            .cache
            .as_ref()
            .is_some_and(|r| now >= r.stable_from && r.session.is_none_or(|prior| prior == session))
        {
            let ranking = self.cache.as_mut().unwrap();
            for row in &mut ranking.picks {
                row.score = score(now, row.recent);
            }
            return &ranking.picks;
        }
        let ranking = self.rank(session, now);
        // If the current time precedes the stable horizon the visible set
        // may be incomplete even when the next call is beyond that horizon.
        if now < ranking.stable_from {
            self.cache = None;
            self.transient = ranking.picks;
            return &self.transient;
        }
        &self.cache.insert(ranking).picks
    }

    pub fn picks(&self, session: u64, now: i64) -> Vec<LivePick<'_>> {
        self.rank(session, now)
            .picks
            .into_iter()
            .map(|r| {
                let binding = &self.bindings[&self.rows[r.slot]];
                LivePick {
                    slot: r.slot,
                    id: binding.key(),
                    revision: r.revision,
                    recent: r.recent,
                    score: r.score,
                    observed: r.observed != 0,
                    pinned: r.pinned != 0,
                    conflict: (r.conflict != 0).then(|| {
                        binding
                            .family_key
                            .get_or_init(|| r.conflict.to_string())
                            .as_str()
                    }),
                }
            })
            .collect()
    }
}
