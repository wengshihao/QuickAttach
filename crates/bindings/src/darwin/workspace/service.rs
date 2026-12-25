//! One serial owner for bookmarks, native watches, the two-sample scanner,
//! and the ordered document frame. Reconfiguration closes the previous inbox
//! immediately, even while its worker is inside a directory traversal.
use super::record::QuickAttachRecord;
use super::{
    canonical,
    catalog::{Catalog, Document},
    watch::Stream,
    DiskStamp, Event, Identity, Library, Root, Workspace,
};
use crate::darwin::{events::NATIVE, tree::Folder};
use block2::{DynBlock, RcBlock};
use objc2::rc::{autoreleasepool, Retained};
use objc2_foundation::NSData;
use objc2_foundation::{NSArray, NSString};
use quick_core::{
    runtime::{Effect, Signal, Step},
    snapshot::Ranked,
};
use std::{
    collections::HashMap,
    ffi::{c_char, CStr, CString},
    rc::Rc,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, RecvTimeoutError, Sender},
        Arc,
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

pub(super) type BatchHint = Option<Vec<(String, u32)>>;
pub(super) enum Message {
    Hints {
        slot: usize,
        generation: u64,
        pending: Arc<super::watch::Pending>,
    },
    Refresh(Signal),
    Visibility(bool),
    Open(CString),
    Paste {
        folder: CString,
        id: Identity,
        name: Vec<u8>,
        stamp: DiskStamp,
        session: CString,
    },
    Remove(Identity),
    Stop,
}

struct Grant {
    ordinal: usize,
    bookmark: Vec<u8>,
    key: Option<Identity>,
    recursive: bool,
    slot: Option<usize>,
    generation: u64,
}
impl Grant {
    fn resolve(&self, slot: usize) -> Option<Root> {
        let id = self.key?;
        let path = super::bookmarks::resolve(&NSData::with_bytes(&self.bookmark), id)?;
        Root::new(slot, &path, id, self.recursive, NATIVE)
    }
}

#[derive(Default)]
struct Configuration {
    directories: Vec<(String, Option<Identity>)>,
    grants: Vec<Grant>,
    exclusions: Vec<Identity>,
}
pub struct Subscription {
    tx: Sender<Message>,
    closed: Arc<AtomicBool>,
    muted: Arc<AtomicBool>,
}

// Only immutable objects cross to the main queue. The block captures a weak
// window owner and the subscription generation, never the worker itself.
type Delivery =
    dyn Fn(*const NSArray<QuickAttachRecord>, *const NSArray<NSString>, *const NSString, u8);
struct Sink(RcBlock<Delivery>);
// SAFETY: qa_index_start transfers a copy of the delivery block to one
// serial worker. The block only enqueues retained arguments to the main
// thread, where the weak window reference can safely be resolved.
unsafe impl Send for Sink {}
struct Worker {
    config: Configuration,
    streams: Vec<Option<Stream>>,
    tx: Sender<Message>,
    closed: Arc<AtomicBool>,
    muted: Arc<AtomicBool>,
    sink: Sink,
    previous: HashMap<Identity, Retained<QuickAttachRecord>>,
    known: super::Known,
    start: Instant,
    workspace: Workspace,
    library: Library,
    catalog: Catalog,
    // A ticket is replaced in place. A stale timer cannot fire after reset.
    sample: Option<(Instant, bool)>,
    audit: Option<Instant>,
    visible: bool,
    session: CString,
    pasted_in: HashMap<CString, u64>,
    sources: Vec<usize>,
}
fn millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}
impl Worker {
    fn uptime(&self) -> f64 {
        self.start.elapsed().as_secs_f64()
    }
    fn connect(&mut self) {
        let roots = &mut self.workspace.roots;
        for (index, grant) in self.config.grants.iter_mut().enumerate() {
            if self.closed.load(Ordering::Acquire) {
                return;
            }
            if grant.slot.is_some_and(|slot| roots[slot].folder.valid())
                && self.streams[index].is_some()
            {
                continue;
            }
            let slot = grant.slot.unwrap_or(roots.len());
            let Some(root) = grant.resolve(slot) else {
                continue;
            };
            grant.generation = grant.generation.wrapping_add(1);
            self.streams[index] = Stream::new(
                root.folder.path.to_str().unwrap(),
                index,
                grant.generation,
                self.tx.clone(),
            );
            if grant.slot.is_none() {
                roots.push(root);
                self.sources.push(grant.ordinal);
                grant.slot = Some(slot);
            } else if roots[slot].folder != root.folder {
                roots[slot] = root;
            }
        }
    }
    fn missing(&self, g: &Grant) -> bool {
        g.slot.is_none_or(|s| self.workspace.roots[s].missing)
    }
    fn plan_audit(&mut self) {
        let active = self.visible
            || self
                .config
                .grants
                .iter()
                .enumerate()
                .any(|(i, g)| self.missing(g) || self.streams[i].is_none());
        self.audit = self
            .library
            .audit_delay(self.uptime(), active)
            .map(|s| Instant::now() + Duration::from_secs_f64(s));
    }
    fn request(&mut self, signal: Signal) {
        if self.config.grants.is_empty() {
            return;
        }
        if matches!(signal, Signal::Reset | Signal::Prime) {
            self.workspace.reset();
        }
        let step = self.library.request(signal, self.uptime());
        self.apply(step);
    }
    fn apply(&mut self, step: Step) {
        if step.publish {
            self.publish(false)
        }
        match step.effect {
            Effect::Read | Effect::Verify => {
                self.sample = Some((
                    Instant::now() + Duration::from_secs_f64(step.delay),
                    step.effect == Effect::Read,
                ));
                if self.library.full() {
                    self.audit = None;
                }
            }
            Effect::Audit => self.plan_audit(),
            Effect::None => (),
        }
    }
    fn sample(&mut self, first: bool) {
        if first && self.library.full() && !self.library.shallow() {
            self.connect();
        }
        let stop = || self.closed.load(Ordering::Acquire);
        let now = millis();
        let rows = self.workspace.read(&self.library, first, &stop);
        if stop() {
            return;
        }
        let step = if first {
            let action = self.library.sampled(rows.scan.files.is_empty());
            self.workspace.before = Some(rows);
            action
        } else {
            let Some(before) = self.workspace.before.take() else {
                return;
            };
            let start = self.start;
            let action = self
                .workspace
                .verify(&mut self.library, before, rows, now, || {
                    start.elapsed().as_secs_f64()
                });
            self.catalog.scanned(&self.workspace.published);
            action
        };
        self.apply(step);
    }
    fn publish(&mut self, explicit: bool) {
        if self.closed.load(Ordering::Acquire) {
            return;
        }
        let missing: Vec<_> = self
            .config
            .grants
            .iter()
            .filter(|g| self.missing(g))
            .map(|g| g.ordinal)
            .collect();
        let session = self
            .pasted_in
            .get(&self.session)
            .copied()
            .unwrap_or_default();
        let ranking = self.catalog.publish(
            &mut self.library.catalog,
            &self.workspace.rules.properties,
            session,
            millis(),
        );
        let view = View {
            docs: &self.catalog.frame,
            sources: &self.sources,
            missing: &missing,
            failed: ranking.is_none(),
            picks: ranking.unwrap_or_default(),
            session: &self.session,
            explicit,
        };
        self.known.publish(view.picks.iter().map(|pick| {
            let doc = &view.docs[pick.slot];
            (doc.folder.clone(), &*doc.name, doc.stamp)
        }));
        let (rows, errors) = view.materialize(&self.config, &mut self.previous);
        let origin = NSString::from_str(&view.session.to_string_lossy());
        self.sink
            .0
            .call((&*rows, &*errors, &*origin, view.explicit.into()));
    }
    fn hints(&mut self, index: usize, generation: u64, batch: BatchHint) {
        if self.muted.load(Ordering::Acquire) {
            return;
        }
        let grant = &self.config.grants[index];
        if grant.generation != generation {
            return;
        }
        let Some(slot) = grant.slot else { return };
        let Some(batch) = batch else {
            return self.request(Signal::Reset);
        };
        let events = &mut self.workspace.roots[slot].events;
        let mut affected = false;
        for (raw, flags) in batch {
            match events.record(&canonical(&raw), &raw, flags) {
                Event::Ignore => (),
                Event::Read => affected = true,
                Event::Audit => return self.request(Signal::Reset),
            }
        }
        if affected {
            self.request(Signal::Event);
        }
    }
    fn handle(&mut self, message: Message) {
        match message {
            Message::Hints {
                slot,
                generation,
                pending,
            } => self.hints(slot, generation, pending.take()),
            Message::Refresh(signal) => self.request(signal),
            Message::Visibility(value) => {
                self.visible = value;
                if !self.config.grants.is_empty() {
                    self.plan_audit()
                }
            }
            Message::Open(session) => {
                self.session = session;
                if self.library.publish_on_open() {
                    self.publish(false);
                }
                self.request(Signal::Reconcile);
            }
            Message::Paste {
                folder,
                id,
                name,
                stamp,
                session,
            } => {
                if session != self.session {
                    return;
                }
                let next = self.pasted_in.len() as u64 + 1;
                let token = if session.is_empty() {
                    0
                } else {
                    *self.pasted_in.entry(session).or_insert(next)
                };
                let folder = Arc::new(Folder {
                    source: usize::MAX,
                    path: folder,
                    id,
                    parent: None,
                });
                self.catalog.add(Document {
                    name: name.into(),
                    stamp,
                    folder,
                    cloud: false,
                    observed: None,
                    session: token,
                });
                self.publish(true);
            }
            Message::Remove(id) => {
                self.catalog.remove(id);
                self.publish(true);
            }
            Message::Stop => (),
        }
    }
    fn run(&mut self, rx: Receiver<Message>) {
        autoreleasepool(|_| {
            self.workspace
                .rules
                .excluded
                .extend(self.config.exclusions.iter().copied());
            self.connect();
            self.request(if self.config.grants.iter().any(|g| g.recursive) {
                Signal::Prime
            } else {
                Signal::Reset
            });
        });
        while !self.closed.load(Ordering::Acquire) {
            let due = self.sample.map(|s| s.0).into_iter().chain(self.audit).min();
            let event = match due {
                None => rx.recv().ok(),
                Some(deadline) if deadline <= Instant::now() => None,
                Some(deadline) => {
                    match rx.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
                        Ok(msg) => Some(msg),
                        Err(RecvTimeoutError::Timeout) => None,
                        Err(RecvTimeoutError::Disconnected) => break,
                    }
                }
            };
            if matches!(event, Some(Message::Stop)) {
                break;
            }
            autoreleasepool(|_| {
                if let Some(message) = event {
                    self.handle(message)
                } else if self.sample.is_some_and(|s| s.0 <= Instant::now()) {
                    let (_, first) = self.sample.take().unwrap();
                    self.sample(first);
                } else if self.audit.take().is_some() {
                    self.request(Signal::Audit)
                }
            });
        }
    }
}

pub struct View<'a> {
    docs: &'a [Rc<Document>],
    sources: &'a [usize],
    missing: &'a [usize],
    failed: bool,
    picks: &'a [Ranked],
    session: &'a CStr,
    explicit: bool,
}
impl View<'_> {
    fn materialize(
        &self,
        config: &Configuration,
        previous: &mut HashMap<Identity, Retained<QuickAttachRecord>>,
    ) -> (
        Retained<NSArray<QuickAttachRecord>>,
        Retained<NSArray<NSString>>,
    ) {
        let names: Vec<_> = config
            .directories
            .iter()
            .map(|(id, key)| (NSString::from_str(id), *key))
            .collect();
        let mut errors = Vec::new();
        for &ordinal in self.missing {
            if let Some((id, _)) = names.get(ordinal) {
                errors.push(id.clone())
            }
        }
        let mut failed = self.failed;
        let mut rows = Vec::with_capacity(self.picks.len());
        let paste = NSString::from_str("paste");
        let mut next = HashMap::with_capacity(self.picks.len());
        for &pick in self.picks {
            let doc = &self.docs[pick.slot];
            let source = if doc.folder.source == usize::MAX {
                Some(&*paste)
            } else {
                self.sources
                    .get(doc.folder.source)
                    .and_then(|&ordinal| names.get(ordinal))
                    .filter(|(_, key)| *key == doc.folder.ancestors().last().map(|root| root.id))
                    .map(|(id, _)| &**id)
            };
            let key = doc.stamp.identity;
            let Some(record) = source
                .and_then(|id| QuickAttachRecord::published(previous.get(&key), doc, pick, id))
            else {
                failed = true;
                continue;
            };
            next.insert(key, record.clone());
            rows.push(record);
        }
        if failed {
            errors.push(NSString::from_str("core"))
        }
        *previous = next;
        (
            NSArray::from_retained_slice(&rows),
            NSArray::from_retained_slice(&errors),
        )
    }
}
impl Configuration {
    fn capture(entries: &objc2_foundation::NSArray<super::grants::QuickAttachDirectory>) -> Self {
        let mut config = Self::default();
        for (ordinal, entry) in entries.iter().enumerate() {
            let key = entry.identity();
            config
                .directories
                .push((entry.source_id().to_string(), key));
            // Even a disabled grant must block recursion from its parent.
            config.exclusions.extend(key);
            if entry.enabled() {
                config.grants.push(Grant {
                    ordinal,
                    key,
                    bookmark: entry.data(),
                    recursive: entry.recursive(),
                    slot: None,
                    generation: 0,
                });
            }
        }
        config
    }
}
#[no_mangle]
pub(super) unsafe extern "C" fn qa_index_start(
    entries: &objc2_foundation::NSArray<super::grants::QuickAttachDirectory>,
    session: *const c_char,
    visible: bool,
    update: &DynBlock<Delivery>,
) -> *mut Subscription {
    let config = Configuration::capture(entries);
    let session = CStr::from_ptr(session).to_owned();
    let sink = Sink(update.copy());
    let (tx, rx) = mpsc::channel();
    let closed = Arc::new(AtomicBool::new(false));
    let muted = Arc::new(AtomicBool::new(false));
    let known = super::Known::new();
    let client = Subscription {
        tx: tx.clone(),
        closed: closed.clone(),
        muted: muted.clone(),
    };
    let result = std::thread::Builder::new()
        .name("QuickAttach files".into())
        .spawn(move || {
            let Some(workspace) = autoreleasepool(|_| Workspace::new()) else {
                return;
            };
            let mut worker = Worker {
                streams: (0..config.grants.len()).map(|_| None).collect(),
                config,
                tx,
                closed,
                muted,
                sink,
                previous: HashMap::new(),
                known,
                start: Instant::now(),
                workspace,
                library: Library::default(),
                catalog: autoreleasepool(|_| Catalog::default()),
                sources: vec![],
                sample: None,
                audit: None,
                visible,
                session,
                pasted_in: HashMap::new(),
            };
            worker.run(rx)
        });
    if result.is_err() {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(client))
}
#[no_mangle]
pub unsafe extern "C" fn qa_index_stop(client: *mut Subscription) {
    if !client.is_null() {
        let client = Box::from_raw(client);
        client.closed.store(true, Ordering::Release);
        let _ = client.tx.send(Message::Stop);
    }
}
#[no_mangle]
pub extern "C" fn qa_index_signal(client: &Subscription, kind: u8) {
    let message = match kind {
        0 => Message::Refresh(Signal::Reset),
        1 => Message::Refresh(Signal::Reconcile),
        2 => Message::Refresh(Signal::Audit),
        3 | 4 => Message::Visibility(kind == 4),
        5 | 6 => return client.muted.store(kind == 6, Ordering::Release),
        _ => return,
    };
    let _ = client.tx.send(message);
}
#[no_mangle]
pub unsafe extern "C" fn qa_index_open(client: &Subscription, session: *const c_char) {
    let _ = client
        .tx
        .send(Message::Open(CStr::from_ptr(session).to_owned()));
}
#[no_mangle]
pub unsafe extern "C" fn qa_index_paste(
    client: &Subscription,
    folder: *const c_char,
    id: Identity,
    name: *const c_char,
    stamp: DiskStamp,
    session: *const c_char,
) {
    let _ = client.tx.send(Message::Paste {
        folder: CStr::from_ptr(folder).to_owned(),
        id,
        name: CStr::from_ptr(name).to_bytes().into(),
        stamp,
        session: CStr::from_ptr(session).to_owned(),
    });
}
#[no_mangle]
pub extern "C" fn qa_index_remove(client: &Subscription, id: Identity) {
    let _ = client.tx.send(Message::Remove(id));
}
