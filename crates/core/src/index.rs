//! Source-local indexing. The host proves identity, path stability and file
//! accessibility. Only numeric metadata survives between scans.
use std::cmp::{Ordering, Reverse};
use std::collections::HashMap;

#[repr(C)]
#[derive(Debug, Copy, Clone, PartialEq, Eq, Hash, Default)]
pub struct Identity {
    pub device: i32,
    pub birth_ns: u32,
    pub inode: u64,
    pub birth: i64,
}

// Compare the decimal protocol fields without formatting an ID per tie.
// A field that ends first sorts first ('.' precedes all digits). Compare the
// common prefix by dividing the longer value so even u64::MAX is safe.
fn decimal(a: u64, b: u64) -> Ordering {
    if a == b || a == 0 || b == 0 {
        return a.cmp(&b);
    }
    let (x, y) = (a.ilog10(), b.ilog10());
    match x.cmp(&y) {
        Ordering::Equal => a.cmp(&b),
        Ordering::Less => a.cmp(&(b / 10u64.pow(y - x))).then(Ordering::Less),
        Ordering::Greater => (a / 10u64.pow(x - y)).cmp(&b).then(Ordering::Greater),
    }
}

fn signed(a: i64, b: i64) -> Ordering {
    (a >= 0)
        .cmp(&(b >= 0))
        .then_with(|| decimal(a.unsigned_abs(), b.unsigned_abs()))
}

impl Identity {
    pub(crate) fn protocol_cmp(self, rhs: Self) -> Ordering {
        signed(self.device as i64, rhs.device as i64)
            .then_with(|| decimal(self.inode, rhs.inode))
            .then_with(|| signed(self.birth, rhs.birth))
            .then_with(|| decimal(self.birth_ns as u64, rhs.birth_ns as u64))
    }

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
        let ready = self.prepare(samples, now, full, rows);
        rows[..ready].sort_unstable_by(Self::compare(samples, now));
    }

    /// Keep the full stable history but only order as many records per
    /// grant as the host needs. Rejected candidates trigger another batch
    /// from the unsorted remainder, never an arbitrary cutoff.
    pub(crate) fn visit(
        &mut self,
        samples: &[Sample],
        now: i64,
        full: bool,
        mut consume: impl FnMut(&Selection) -> bool,
    ) {
        let mut rows = vec![Selection::default(); samples.len()];
        let ready = self.prepare(samples, now, full, &mut rows);
        let (ranked, retry) = rows.split_at_mut(ready);
        let source = |r: &Selection| samples[r.index].source;
        if !ranked.is_sorted_by_key(source) {
            ranked.sort_unstable_by_key(source);
        }
        let compare = Self::compare(samples, now);
        for mut group in ranked.chunk_by_mut(|a, b| source(a) == source(b)) {
            let mut used = 0;
            while used < SOURCE_LIMIT && !group.is_empty() {
                let size = group.len().min((SOURCE_LIMIT - used).max(32));
                if size < group.len() {
                    group.select_nth_unstable_by(size, &compare);
                }
                let (batch, rest) = group.split_at_mut(size);
                batch.sort_unstable_by(&compare);
                for item in batch {
                    if consume(item) {
                        used += 1;
                        if used == SOURCE_LIMIT {
                            break;
                        }
                    }
                }
                group = rest;
            }
        }
        for row in retry {
            consume(row);
        }
    }

    fn prepare(
        &mut self,
        samples: &[Sample],
        now: i64,
        full: bool,
        rows: &mut [Selection],
    ) -> usize {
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
        rows[ready..].reverse();
        ready
    }

    fn compare(samples: &[Sample], now: i64) -> impl Fn(&Selection, &Selection) -> Ordering + '_ {
        let key = move |row: &Selection| {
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
        move |a, b| {
            key(a).cmp(&key(b)).then_with(|| {
                samples[a.index]
                    .identity
                    .protocol_cmp(samples[b.index].identity)
            })
        }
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numeric_comparison_matches_protocol_even_for_prefixes_and_extremes() {
        let mut numbers = vec![
            0,
            1,
            2,
            9,
            10,
            11,
            19,
            20,
            99,
            101,
            u64::MAX,
            i64::MIN as u64,
        ];
        for n in 1..=19 {
            let p = 10u64.pow(n);
            numbers.extend([p - 1, p, p + 1, u64::MAX / p]);
        }
        for &a in &numbers {
            for &b in &numbers {
                assert_eq!(decimal(a, b), a.to_string().cmp(&b.to_string()));
                let make = |n: u64| Identity {
                    device: (n as i32) % 7,
                    inode: n % 10,
                    birth: n as i64,
                    birth_ns: n as u32,
                };
                let (x, y) = (make(a), make(b));
                assert_eq!(x.protocol_cmp(y), x.protocol_key().cmp(&y.protocol_key()));
            }
        }
    }

    #[test]
    fn partitioned_walk_matches_full_order_with_backfill_retries_and_ties() {
        let mut partial = Index::default();
        let mut all = Index::default();
        let mut seed = 4u64;
        let mut rows = vec![];
        for inode in 0..8192 {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
            rows.push(Sample {
                identity: Identity {
                    inode,
                    ..Default::default()
                },
                size: 100,
                modified: (seed % 41) as i64,
                source: ((seed >> 40) % 4) as u32,
                stable: (!seed.is_multiple_of(11)) as u8,
                notified: (seed.is_multiple_of(23)) as u8,
                ..Default::default()
            });
        }
        for (now, full, skip) in [(50, true, 0), (53, false, 1), (20, true, 4), (80, true, 9)] {
            rows.rotate_left(7);
            let accepted = |row: &Selection| row.retry == 0 && row.index % 10 >= skip;
            let signature = |row: &Selection| (row.index, row.observed_at, row.observed, row.retry);
            let mut counts = [0; 4];
            let mut expected = vec![];
            for item in all.plan(&rows, now, full) {
                let slot = &mut counts[rows[item.index].source as usize];
                if item.retry != 0 || *slot < SOURCE_LIMIT {
                    expected.push(signature(&item));
                    *slot += usize::from(accepted(&item));
                }
            }
            let mut actual = vec![];
            partial.visit(&rows, now, full, |item| {
                actual.push(signature(item));
                accepted(item)
            });
            assert_eq!(actual, expected);
        }
    }
}
