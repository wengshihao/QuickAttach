//! Portable rules. No system clock, absolute paths or platform handles.
pub mod activation;
pub mod images;
pub mod index;
pub mod itinerary;
pub mod list;
mod live;
pub use live::{Change, LiveCatalog, LivePick};
pub mod navigation;
pub mod pdf;
pub mod picker;
pub mod placement;
pub mod runtime;
pub mod search;
pub mod session;
pub mod snapshot;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::sync::OnceLock;

#[derive(Clone, Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct Event {
    pub event_id: String,
    pub at: i64,
    pub id: String,
    pub revision: u64,
    pub kind: String,
    pub evidence: String,
    pub source_id: String,
    pub file_kind: Option<String>,
    pub size_bytes: u64,
    pub mtime: i64,
    pub availability: Option<bool>,
    pub group: Option<String>,
    pub generated_in: Option<String>,
}

#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct Context {
    pub now: i64,
    pub session_id: String,
    pub revision: u64,
    pub trigger: String,
    pub policy: String,
    pub adaptive: bool,
    pub verified: bool,
    pub allowed_kinds: Option<Vec<String>>,
    pub host_class: Option<String>,
    pub switch_at: Option<i64>,
    pub personalized: bool,
    pub limit: Option<usize>,
}
#[derive(Serialize, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Item {
    pub id: String,
    pub revision: u64,
    pub recent_at: i64,
    pub score: f64,
    pub reasons: Vec<&'static str>,
    pub conflict_group: Option<String>,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Decision {
    pub session_id: String,
    pub revision: u64,
    pub mode: &'static str,
    pub items: Vec<Item>,
}
struct Entry {
    file: Event,
    observed: Option<i64>,
}
#[derive(Default)]
pub struct Engine {
    entries: BTreeMap<String, Entry>,
    seen: BTreeSet<String>,
    history: Vec<Event>,
}

#[derive(Deserialize)]
struct Weights {
    half_life_ms: f64,
    window_ms: i64,
    recent: f64,
    generated: f64,
    transition: f64,
    preference: f64,
    single: f64,
    gap: f64,
    list: f64,
}
const POLICY: &str = include_str!("../context-v1.json");

fn weights() -> &'static Weights {
    static WEIGHTS: OnceLock<Weights> = OnceLock::new();
    WEIGHTS.get_or_init(|| serde_json::from_str(POLICY).expect("versioned constants"))
}

fn score(now: i64, recent: i64) -> f64 {
    2f64.powf(-(now.saturating_sub(recent) as f64) / weights().half_life_ms)
}

impl Entry {
    fn next(file: Event, old: Option<&Entry>) -> Option<Self> {
        let observed = match file.kind.as_str() {
            "added" | "changed" | "paste" => Some(file.at),
            "moved" => old.and_then(|p| p.observed),
            "snapshot" | "removed" => None,
            _ => return None,
        };
        Some(Self { file, observed })
    }

    fn pinned(&self, session: &str) -> bool {
        !session.is_empty()
            && self.file.kind == "paste"
            && self.file.generated_in.as_deref() == Some(session)
    }
}

impl Engine {
    pub fn ingest(&mut self, events: Vec<Event>) {
        for e in events {
            if e.id.is_empty() || e.event_id.is_empty() || !self.seen.insert(e.event_id.clone()) {
                continue;
            }
            if matches!(e.kind.as_str(), "selected" | "delivered") {
                if self.resolves(&e.id, e.revision)
                    && e.kind == "selected"
                    && !e.source_id.is_empty()
                {
                    self.history.push(e);
                }
                continue;
            }
            let previous = self.entries.get(&e.id);
            if previous.is_some_and(|p| p.file.revision >= e.revision) {
                continue;
            }
            if let Some(entry) = Entry::next(e, previous) {
                self.entries.insert(entry.file.id.clone(), entry);
            }
        }
    }
    pub fn resolves(&self, id: &str, revision: u64) -> bool {
        self.entries.get(id).is_some_and(|p| {
            p.file.revision == revision
                && p.file.kind != "removed"
                && p.file.availability != Some(false)
        })
    }
    pub fn suggest(&self, c: &Context) -> Decision {
        let w = weights();
        let mut items = Vec::new();
        let mut groups = BTreeMap::new();
        let mut choices: BTreeMap<&str, usize> = BTreeMap::new();
        if c.personalized {
            if let Some(host) = &c.host_class {
                for h in &self.history {
                    if h.at < c.now && h.evidence == *host {
                        *choices.entry(&h.source_id).or_default() += 1
                    }
                }
            }
        }
        for p in self.entries.values() {
            let f = &p.file;
            if !self.resolves(&f.id, f.revision) || f.at > c.now {
                continue;
            }
            if let Some(kinds) = &c.allowed_kinds {
                if kinds.is_empty()
                    || f.file_kind
                        .as_ref()
                        .is_some_and(|kind| !kinds.contains(kind))
                {
                    continue;
                }
            }
            let mut reasons = vec![if p.observed.is_some() {
                "observed"
            } else {
                "modified"
            }];
            let recent_at = p.observed.unwrap_or(f.mtime).min(c.now);
            let mut score = score(c.now, recent_at);
            let generated =
                f.generated_in.as_ref() == Some(&c.session_id) && !c.session_id.is_empty();
            if c.policy == "context-v1" {
                score *= w.recent;
                if generated {
                    score += w.generated;
                    reasons.push("generated")
                }
                if let (Some(s), Some(t)) = (c.switch_at, p.observed) {
                    if t <= s
                        && s <= c.now
                        && s.saturating_sub(t) <= w.window_ms
                        && matches!(f.kind.as_str(), "changed" | "added")
                    {
                        score += w.transition;
                        reasons.push("beforeSwitch")
                    }
                }
                if let Some(count) = choices.get(f.source_id.as_str()) {
                    score += w.preference * (*count as f64 + 1.0)
                        / (choices.values().sum::<usize>() as f64 + 2.0);
                    reasons.push("history")
                }
            }
            if p.pinned(&c.session_id) {
                reasons.push("pinned")
            }
            if let Some(g) = &f.group {
                *groups.entry(g).or_insert(0) += 1
            }
            items.push(Item {
                id: f.id.clone(),
                revision: f.revision,
                recent_at,
                score,
                reasons,
                conflict_group: f.group.clone(),
            });
        }
        for i in &mut items {
            if i.conflict_group.as_ref().is_some_and(|g| groups[g] < 2) {
                i.conflict_group = None
            }
        }
        items.sort_by(|a, b| {
            b.reasons
                .contains(&"pinned")
                .cmp(&a.reasons.contains(&"pinned"))
                .then_with(|| {
                    if c.policy == "context-v1" {
                        b.score.total_cmp(&a.score)
                    } else {
                        std::cmp::Ordering::Equal
                    }
                })
                .then(b.recent_at.cmp(&a.recent_at))
                // Saves discovered in one filesystem batch share an observation
                // time. Use the last write to distinguish them before the ID.
                .then_with(|| {
                    if c.policy == "recent-v2" {
                        let modified = |item: &Item| self.entries[&item.id].file.mtime.min(c.now);
                        modified(b).cmp(&modified(a))
                    } else {
                        std::cmp::Ordering::Equal
                    }
                })
                .then_with(|| a.id.cmp(&b.id))
        });
        items.truncate(c.limit.unwrap_or(5));
        let mode = if c.trigger == "auto" && !c.verified {
            "manual"
        } else if !c.adaptive {
            "fixed"
        } else if items.iter().any(|i| {
            i.conflict_group.is_some()
                && items
                    .iter()
                    .filter(|j| j.conflict_group == i.conflict_group)
                    .count()
                    > 1
        }) {
            "pair"
        } else if let Some(first) = items.first() {
            let lead = first.score - items.get(1).map_or(0.0, |x| x.score);
            if first.score >= w.single && lead >= w.gap {
                "single"
            } else if first.score >= w.list {
                "list"
            } else if c.trigger == "auto" {
                "quiet"
            } else {
                "fixed"
            }
        } else if c.trigger == "auto" {
            "quiet"
        } else {
            "fixed"
        };
        Decision {
            session_id: c.session_id.clone(),
            revision: c.revision,
            mode,
            items,
        }
    }
    pub fn request(&mut self, data: &[u8]) -> Result<Value, serde_json::Error> {
        let mut v: Value = serde_json::from_slice(data)?;
        if v["version"] != 1 {
            return Ok(json!({"error":"version"}));
        }
        if let Some(pages) = v.get_mut("pages") {
            let pages: Vec<Page> = serde_json::from_value(pages.take())?;
            return Ok(json!({"area":page(&pages,false),"interior":page(&pages,true)}));
        }
        if let Some(events) = v.get_mut("events") {
            self.ingest(serde_json::from_value(events.take())?)
        }
        if let Some(q) = v.get_mut("query") {
            return serde_json::to_value(self.suggest(&serde_json::from_value(q.take())?));
        }
        Ok(json!({"ok":true}))
    }
}

#[repr(C)]
#[derive(Deserialize, Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Page {
    pub area: u64,
    pub interior: u64,
}
pub fn page(pages: &[Page], interior: bool) -> Option<usize> {
    let mut winner = None;
    let mut best = 0;
    for (i, p) in pages.iter().enumerate() {
        let n = if interior { p.interior } else { p.area };
        if n > best {
            best = n;
            winner = Some(i + 1)
        }
    }
    winner
}
pub mod updates;
