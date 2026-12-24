//! Source-local indexing. The host proves identity, path stability and file
//! accessibility. Only numeric metadata survives between scans.
use std::cell::OnceCell;
use std::cmp::Reverse;
use std::collections::HashMap;

#[repr(C)]
#[derive(Debug, Copy, Clone, PartialEq, Eq, Hash, Default)]
pub struct Identity {
    pub device: i32,
    pub birth_ns: u32,
    pub inode: u64,
    pub birth: i64,
}

impl Identity {
    pub(crate) fn protocol_key(self) -> String {
        format!(
            "{}.{}.{}.{}",
            self.device, self.inode, self.birth, self.birth_ns
        )
    }
}

#[repr(C)]
#[derive(Copy, Clone, Default)]
pub struct Sample {
    pub identity: Identity,
    pub modified: i64,
    pub size: i64,
    pub mtime_ns: u32,
    pub source: u32,
    pub stable: u8,
    pub notified: u8,
}

#[repr(C)]
#[derive(Clone, Copy, Default, Debug)]
pub struct Selection {
    pub index: usize,
    pub observed_at: i64,
    pub observed: u8,
    pub retry: u8,
}

#[derive(Debug, Copy, Clone, PartialEq, Eq)]
struct Content {
    modified: i64,
    size: i64,
    mtime_ns: u32,
    seen: bool,
}

#[derive(Default)]
pub struct Index {
    prior: HashMap<Identity, Content>,
    observed: HashMap<Identity, i64>,
    last_full_count: usize,
    capped: Vec<bool>,
}

pub const RECENT_LIMIT: usize = 100;
pub const SOURCE_LIMIT: usize = RECENT_LIMIT * 2;

impl Index {
    /// The adapter supplies one row per identity. Keep all stable rows ordered
    /// so a failed platform check can be backfilled past the source limit.
    pub fn plan(&mut self, samples: &[Sample], now: i64, full: bool) -> Vec<Selection> {
        let mut rows = vec![Selection::default(); samples.len()];
        self.plan_into(samples, now, full, &mut rows);
        rows
    }

    /// Write into host storage. Only stable rows participate in sorting.
    pub fn plan_into(&mut self, samples: &[Sample], now: i64, full: bool, rows: &mut [Selection]) {
        assert_eq!(samples.len(), rows.len());
        let mut ready = 0;
        let mut pending = rows.len();
        if full {
            self.prior
                .reserve(samples.len().saturating_sub(self.prior.len()));
            self.capped.clear();
        }
        let mut observed = HashMap::with_capacity(self.observed.len());
        for (index, s) in samples.iter().enumerate() {
            if s.stable == 0 {
                pending -= 1;
                rows[pending] = Selection {
                    index,
                    retry: 1,
                    ..Default::default()
                };
                continue;
            }
            // ctime is checked by the adapter for stability. Finder tags alone
            // must not promote old files. Cold stamps survive partial passes.
            let id = s.identity;
            let stamp = Content {
                modified: s.modified,
                size: s.size,
                mtime_ns: s.mtime_ns,
                seen: full,
            };
            let old = self.prior.insert(id, stamp);
            let event = if old
                == Some(Content {
                    seen: false,
                    ..stamp
                }) {
                self.observed.get(&id).copied()
            } else {
                (s.notified != 0).then_some(now)
            };
            if let Some(at) = event {
                observed.insert(id, at);
            }
            rows[ready] = Selection {
                index,
                observed_at: event.unwrap_or_default(),
                observed: event.is_some() as u8,
                retry: 0,
            };
            ready += 1;
        }
        self.observed = observed;
        if full {
            // Reuse the table instead of allocating a second full history.
            self.prior
                .retain(|_, stamp| std::mem::take(&mut stamp.seen));
            self.last_full_count = self.prior.len();
            if self.prior.capacity() > self.prior.len().saturating_mul(4).max(1024) {
                self.prior.shrink_to_fit();
            }
        }
        let key = |row: &Selection| {
            let s = &samples[row.index];
            let recent = if row.observed != 0 {
                row.observed_at
            } else {
                s.modified
            };
            (
                s.source,
                Reverse(recent.min(now)),
                Reverse(s.modified.min(now)),
            )
        };
        // Only allocate textual IDs when timestamps collide. Lexical ties
        // must match recent-v2 down to the order of e.g. IDs 10 and 2.
        let ties = OnceCell::new();
        rows[..ready].sort_unstable_by(|a, b| {
            key(a).cmp(&key(b)).then_with(|| {
                let ids = ties.get_or_init(|| vec![OnceCell::new(); samples.len()]);
                ids[a.index]
                    .get_or_init(|| samples[a.index].identity.protocol_key())
                    .cmp(ids[b.index].get_or_init(|| samples[b.index].identity.protocol_key()))
            })
        });
        rows[ready..].reverse();
    }

    /// Only the host knows which files passed its final access checks. Once
    /// a source has hit the cap, refill it after a large batch deletion.
    pub fn finish(&mut self, accepted: &[usize]) -> bool {
        self.capped.resize(accepted.len(), false);
        let mut refill = self.needs_sweep();
        for (capped, count) in self.capped.iter_mut().zip(accepted) {
            *capped |= *count >= SOURCE_LIMIT;
            refill |= *capped && *count < RECENT_LIMIT;
        }
        refill
    }

    pub fn needs_sweep(&self) -> bool {
        self.prior.len() > self.last_full_count.saturating_add(1024)
    }
}
