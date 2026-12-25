//! The file service is driven by host events. All clocks are explicit.
//! The host owns file capabilities, timers and the serial executor. No queued
//! work can commit once its ticket or its owning Library has been replaced.
use crate::index::{Identity, Index, Sample, SOURCE_LIMIT};
use crate::snapshot::Snapshot;
use std::collections::HashMap;

const STABILITY: f64 = 0.110;
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Signal {
    Prime,
    Reset,
    Event,
    Reconcile,
    Audit,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
enum Phase {
    #[default]
    Idle,
    Shallow,
    Full,
    Delta,
    Recheck,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Effect {
    #[default]
    None,
    Read,
    Verify,
    Audit,
}

#[derive(Clone, Copy, Debug, Default)]
pub struct Step {
    pub effect: Effect,
    pub publish: bool,
    pub delay: f64,
}

#[derive(Default)]
pub struct Library {
    phase: Phase,
    ticket: u64,
    due: bool,
    started: f64,
    last_audit: f64,
    scan_cost: f64,
    pub catalog: Snapshot,
    index: Index,
    pool: HashMap<Identity, usize>,
    pub reserve: usize,
}

impl Library {
    pub fn ticket(&self) -> u64 {
        self.ticket
    }
    pub fn busy(&self) -> bool {
        self.phase != Phase::Idle
    }
    pub fn full(&self) -> bool {
        matches!(self.phase, Phase::Shallow | Phase::Full)
    }
    pub fn shallow(&self) -> bool {
        self.phase == Phase::Shallow
    }
    pub fn incremental(&self) -> bool {
        self.phase == Phase::Delta
    }
    pub fn publish_on_open(&self) -> bool {
        !self.pool.is_empty() || !self.busy()
    }

    pub fn audit_delay(&self, now: f64, active: bool) -> Option<f64> {
        if self.full() {
            return None;
        }
        let (minimum, multiplier): (f64, f64) = if active { (3., 20.) } else { (180., 100.) };
        Some((self.last_audit + minimum.max(self.scan_cost * multiplier) - now).max(0.))
    }

    fn start(&mut self, phase: Phase, now: f64) -> Step {
        self.ticket = self.ticket.wrapping_add(1);
        self.phase = phase;
        if self.full() {
            self.started = now;
        }
        Step {
            effect: Effect::Read,
            ..Default::default()
        }
    }

    pub fn request(&mut self, signal: Signal, now: f64) -> Step {
        match signal {
            Signal::Reset | Signal::Prime => {
                self.due = false;
                self.start(
                    if signal == Signal::Prime {
                        Phase::Shallow
                    } else {
                        Phase::Full
                    },
                    now,
                )
            }
            Signal::Event if !self.busy() => self.start(Phase::Delta, now),
            Signal::Event => Step::default(),
            Signal::Reconcile | Signal::Audit if self.busy() => {
                if self.incremental() {
                    self.phase = Phase::Recheck;
                }
                self.due |= signal == Signal::Audit && !self.full();
                Step::default()
            }
            Signal::Reconcile => self.start(Phase::Recheck, now),
            Signal::Audit => self.start(Phase::Full, now),
        }
    }

    pub fn sampled(&mut self, empty: bool) -> Step {
        if self.shallow() && empty {
            self.phase = Phase::Full;
            return Step {
                effect: Effect::Read,
                ..Default::default()
            };
        }
        Step {
            effect: Effect::Verify,
            delay: STABILITY,
            ..Default::default()
        }
    }

    /// Pair both passes in one table. A native slot is never an identity:
    /// the same file can arrive in a different order, via a hard link, or
    /// via both a watcher and a cached row. First path wins in both passes.
    pub fn observe(
        &mut self,
        before: &[Identity],
        after: &[Identity],
        sources: usize,
        now: i64,
        inspect: impl FnMut(usize, Option<usize>) -> Sample,
        visit: impl FnMut(&crate::index::Selection, Option<usize>) -> bool,
    ) -> Cycle {
        self.observe_iter(
            before.iter().copied(),
            after.iter().copied(),
            sources,
            now,
            inspect,
            visit,
        )
    }

    /// Read strided host records in place instead of allocating parallel identity arrays.
    pub fn observe_iter(
        &mut self,
        before: impl ExactSizeIterator<Item = Identity>,
        after: impl ExactSizeIterator<Item = Identity>,
        sources: usize,
        now: i64,
        mut inspect: impl FnMut(usize, Option<usize>) -> Sample,
        mut visit: impl FnMut(&crate::index::Selection, Option<usize>) -> bool,
    ) -> Cycle {
        let mut seen = HashMap::with_capacity(before.len().max(after.len()));
        for (i, id) in before.enumerate() {
            seen.entry(id).or_insert(Some(i));
        }
        let mut slots = Vec::with_capacity(after.len());
        let mut samples = Vec::with_capacity(after.len());
        for (i, id) in after.enumerate() {
            let old = match seen.insert(id, None) {
                Some(None) => continue, // Already consumed in this pass.
                Some(Some(old)) => Some(old),
                None => None,
            };
            let mut sample = inspect(i, old);
            sample.identity = id;
            if old.is_none() {
                sample.stable = 0
            }
            samples.push(sample);
            slots.push(i);
        }
        drop(seen);
        self.settle(&samples, sources, now, |selection, old| {
            let mut mapped = *selection;
            mapped.index = slots[selection.index];
            // A notified file requires a fresh native check even on a cache hit.
            let reusable = old.filter(|_| samples[selection.index].notified == 0);
            visit(&mapped, reusable)
        })
    }

    /// Validation is synchronous, ordered, and allowed to reject a file.
    /// A rejected high-ranked row never consumes a source's capacity. The
    /// host returns native files in acceptance order and retains retry rows.
    pub fn settle(
        &mut self,
        samples: &[Sample],
        sources: usize,
        now: i64,
        mut visit: impl FnMut(&crate::index::Selection, Option<usize>) -> bool,
    ) -> Cycle {
        let full = self.full();
        let mut counts = vec![0; sources];
        let mut next =
            HashMap::with_capacity(samples.len().min(sources.saturating_mul(SOURCE_LIMIT)));
        let mut retries = 0;
        self.index.visit(samples, now, full, |row| {
            if row.retry != 0 {
                retries += 1;
                visit(row, None);
                return false;
            }
            let sample = &samples[row.index];
            let Some(used) = counts.get_mut(sample.source as usize) else {
                return false;
            };
            let old = self.pool.get(&sample.identity).copied();
            if !visit(row, old) {
                return false;
            }
            next.insert(sample.identity, next.len());
            *used += 1;
            true
        });
        if self.full() {
            self.reserve = samples.len() - retries;
        }
        self.pool = next;
        Cycle {
            retry: retries != 0,
            refill: self.index.finish(&counts),
        }
    }

    pub fn completed(&mut self, cycle: Cycle, now: f64) -> Step {
        if self.shallow() {
            let publish = !self.pool.is_empty();
            return Step {
                publish,
                ..self.start(Phase::Full, now)
            };
        }
        if self.full() {
            self.last_audit = now;
            self.scan_cost = (now - self.started - STABILITY).max(0.);
            self.phase = Phase::Recheck;
        }
        if cycle.retry {
            return Step {
                effect: Effect::Verify,
                delay: STABILITY,
                publish: true,
            };
        }
        self.phase = Phase::Idle;
        let audit = std::mem::take(&mut self.due);
        if audit || cycle.refill {
            return Step {
                publish: true,
                ..self.start(Phase::Full, now)
            };
        }
        Step {
            effect: Effect::Audit,
            publish: true,
            delay: 0.,
        }
    }
}

pub struct Cycle {
    retry: bool,
    refill: bool,
}
