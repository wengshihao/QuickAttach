//! Single-writer native index. A scan, including sparse saves and retries,
//! runs entirely against native file descriptors and Core Foundation. The UI
//! reads one immutable publication and need not participate in enumeration.
use super::{
    events::Effect as Event,
    properties::Properties,
    scan::DiskStamp,
    tree::{canonical, child_path, Batch, Root, Rules, Validation},
};
mod bookmarks;
mod catalog;
mod grants;
mod record;
mod service;
mod source;
pub(super) use source::file_in;
#[cfg(feature = "offscreen")]
mod inspect;
mod watch;
use quick_core::{
    index::{Identity, Sample},
    runtime::{Effect, Library, Step},
};

#[derive(Default)]
struct Published {
    rows: Batch,
    metadata: Vec<Accepted>,
    cloud_folders: Vec<bool>,
}

#[derive(Default, Copy, Clone)]
struct Accepted {
    cloud: bool,
    previous: Option<usize>,
    observed: Option<i64>,
}

impl Published {
    fn resume(
        &self,
        roots: &[Root],
        batch: &mut Batch,
        incremental: bool,
        first: bool,
        stop: &impl Fn() -> bool,
    ) {
        let mut validation = Validation::default();
        let parents: Vec<_> = self
            .rows
            .folders
            .iter()
            .enumerate()
            .map(|(i, folder)| {
                let events = &roots[folder.source].events;
                let carry = incremental && !events.structural;
                let defer = first && carry && !self.cloud_folders[i];
                if stop() || (!defer && !validation.accepts(folder)) {
                    return None;
                }
                let relevant = carry && folder.affected(events);
                Some((batch.register(folder), carry, relevant))
            })
            .collect();
        for (i, row) in self.rows.scan.files.iter().enumerate() {
            let Some((slot, carry, relevant)) = parents[row.parent] else {
                continue;
            };
            let name = self.rows.scan.name(row);
            let unchanged = carry && !self.metadata[i].cloud;
            let stamp = if unchanged {
                let folder = &self.rows.folders[row.parent];
                if relevant && folder.touched(name, &roots[folder.source].events) {
                    // New observations lead the batch. Never revive an
                    // identity whose former path has been replaced.
                    continue;
                }
                row.stamp
            } else {
                let Some(stamp) = self.rows.stamp(row) else {
                    continue;
                };
                stamp
            };
            batch.scan.push(slot, name, stamp, unchanged, false);
        }
    }

    fn reusable(&self, i: usize, batch: &Batch, new: usize, full: bool) -> bool {
        let Some(old) = self.rows.scan.files.get(i) else {
            return false;
        };
        let row = &batch.scan.files[new];
        if self.metadata[i].cloud || old.stamp != row.stamp {
            return false;
        }
        let folder = &batch.folders[row.parent];
        self.rows.folders[old.parent] == *folder
            && self.rows.scan.name(old) == batch.scan.name(row)
            && (!full || self.rows.stamp(old) == Some(row.stamp))
    }
}

pub struct Workspace {
    rules: Rules,
    roots: Vec<Root>,
    before: Option<Batch>,
    published: Published,
    retry: Batch,
}

impl Workspace {
    fn new() -> Option<Self> {
        Some(Self {
            rules: Rules {
                properties: Properties::new()?,
                excluded: Default::default(),
            },
            roots: vec![],
            before: None,
            published: Published::default(),
            retry: Batch::default(),
        })
    }

    fn reset(&mut self) {
        self.before = None;
        self.retry = Batch::default();
        for root in &mut self.roots {
            root.events.reset();
        }
    }

    fn read(&mut self, lib: &Library, first: bool, stop: &(impl Fn() -> bool + Sync)) -> Batch {
        if lib.full() {
            return Batch::inventory(
                &mut self.roots,
                &self.rules,
                lib.shallow(),
                lib.reserve,
                stop,
            );
        }
        let mut batch = Batch::default();
        batch.scan.reserve(self.published.metadata.len());
        for root in &self.roots {
            if stop() {
                return batch;
            }
            root.sample_changes(&self.rules, &mut batch, stop);
        }
        for entry in &self.retry.scan.files {
            let parent = &self.retry.folders[entry.parent];
            if stop() {
                return batch;
            }
            if !parent.valid() {
                continue;
            }
            let Some(stamp) = self.retry.stamp(entry) else {
                continue;
            };
            let slot = batch.register(parent);
            batch
                .scan
                .push(slot, self.retry.scan.name(entry), stamp, false, false);
        }
        self.published
            .resume(&self.roots, &mut batch, lib.incremental(), first, stop);
        batch
    }

    fn verify(
        &mut self,
        lib: &mut Library,
        before: Batch,
        after: Batch,
        now: i64,
        clock: impl Fn() -> f64,
    ) -> Step {
        let mut published = Published::default();
        let mut retry = Batch::default();
        let full = lib.full();
        let shallow = lib.shallow();
        let folders: Vec<_> = after
            .folders
            .iter()
            .map(|folder| {
                let events = &self.roots[folder.source].events;
                (before.find(folder), folder.affected(events))
            })
            .collect();
        let cycle = lib.observe_iter(
            before.scan.files.iter().map(|f| f.stamp.identity),
            after.scan.files.iter().map(|f| f.stamp.identity),
            self.roots.len(),
            now,
            |i, old| {
                let row = &after.scan.files[i];
                let parent = &after.folders[row.parent];
                let (previous, relevant) = folders[row.parent];
                let stable =
                    old.is_some_and(|p| after.scan.same_version(row, &before.scan, p, previous));
                let event = !row.carried
                    && relevant
                    && parent.touched(after.scan.name(row), &self.roots[parent.source].events);
                Sample {
                    identity: row.stamp.identity,
                    modified: row.stamp.modified,
                    size: row.stamp.size,
                    mtime_ns: row.stamp.modified_ns,
                    source: parent.source as u32,
                    stable: stable.into(),
                    notified: event.into(),
                }
            },
            |selection, old| {
                let row = &after.scan.files[selection.index];
                if selection.retry != 0 {
                    retry.absorb(&after, row);
                    return false;
                }
                let previous = old
                    .filter(|&slot| self.published.reusable(slot, &after, selection.index, full));
                let parent = &after.folders[row.parent];
                let name = after.scan.name(row);
                let cloud = if previous.is_some() {
                    false
                } else {
                    let Some(path) = child_path(&parent.path, name) else {
                        return false;
                    };
                    if super::files::read(&path, false) != Some(row.stamp) {
                        return false;
                    }
                    let Some(cloud) = self.rules.properties.check(&path, false) else {
                        return false;
                    };
                    cloud
                };
                let slot = published.rows.register(parent);
                if slot == published.cloud_folders.len() {
                    published.cloud_folders.push(false);
                }
                published.cloud_folders[slot] |= cloud;
                published
                    .rows
                    .scan
                    .push(slot, name, row.stamp, false, false);
                published.metadata.push(Accepted {
                    cloud,
                    previous,
                    observed: (selection.observed != 0).then_some(selection.observed_at),
                });
                true
            },
        );
        drop(before);
        self.published = published;
        let next = lib.completed(cycle, clock());
        if next.effect == Effect::Verify {
            self.before = Some(after);
            self.retry = retry;
        } else {
            self.retry = Batch::default();
            if !shallow {
                for root in &mut self.roots {
                    root.events.reset();
                }
            }
        }
        next
    }
}

fn identity(key: &str) -> Option<Identity> {
    let mut parts = key.split('.');
    let id = Identity {
        device: parts.next()?.parse().ok()?,
        inode: parts.next()?.parse().ok()?,
        birth: parts.next()?.parse().ok()?,
        birth_ns: parts.next()?.parse().ok()?,
    };
    (parts.next().is_none() && id.birth_ns < 1_000_000_000).then_some(id)
}

mod shortlist;
pub(super) use shortlist::{Known, Shortlist};
