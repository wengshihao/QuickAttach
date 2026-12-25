//! Each stream publishes owned hints only. Filesystem callbacks never borrow a
//! worker, Objective-C view or grant. An invalidate racing a callback is safe.
use super::service::{BatchHint, Message};
use objc2_foundation::{NSArray, NSString};
use std::{
    ffi::{c_char, c_void, CStr},
    ptr::{null, NonNull},
    sync::{mpsc::Sender, Arc, Mutex},
};

type Raw = *mut c_void;
#[repr(C)]
struct Context {
    version: isize,
    info: Raw,
    retain: unsafe extern "C" fn(Raw) -> Raw,
    release: unsafe extern "C" fn(Raw),
    describe: Raw,
}
type Handler = unsafe extern "C" fn(Raw, Raw, usize, *const *const c_char, *const u32, *const u64);
#[link(name = "CoreServices", kind = "framework")]
unsafe extern "C" {
    fn FSEventStreamCreate(
        allocator: *const c_void,
        callback: Handler,
        ctx: *mut Context,
        paths: *const NSArray<NSString>,
        since: u64,
        latency: f64,
        flags: u32,
    ) -> Raw;
    fn FSEventStreamSetDispatchQueue(stream: Raw, queue: *const c_void);
    fn FSEventStreamStart(stream: Raw) -> u8;
    fn FSEventStreamStop(stream: Raw);
    fn FSEventStreamInvalidate(stream: Raw);
    fn FSEventStreamRelease(stream: Raw);
    fn dispatch_get_global_queue(priority: isize, flags: usize) -> *const c_void;
}
// At most one outstanding wake-up per source generation. Bound accumulated
// paths even if the worker is busy with an initial recursive inventory.
const CAPACITY: usize = 512;
#[derive(Default)]
pub(super) struct Pending(Mutex<Option<BatchHint>>);

impl Pending {
    fn submit(&self, len: usize, read: impl FnOnce() -> BatchHint) -> bool {
        let mut queue = self.0.lock().unwrap_or_else(|e| e.into_inner());
        let wake = queue.is_none();
        let current = queue.get_or_insert_with(|| Some(Vec::new()));
        if let Some(events) = current {
            if len > CAPACITY - events.len() {
                *current = None;
            } else if let Some(batch) = read() {
                if batch.len() == len {
                    events.extend(batch);
                } else {
                    *current = None;
                }
            } else {
                *current = None;
            }
        }
        wake
    }

    pub fn take(&self) -> BatchHint {
        self.0
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take()
            .flatten()
    }
}
struct Target {
    pending: Arc<Pending>,
    generation: u64,
    slot: usize,
    tx: Sender<Message>,
}
unsafe extern "C" fn retain(ptr: Raw) -> Raw {
    Arc::increment_strong_count(ptr.cast::<Target>());
    ptr
}
unsafe extern "C" fn release(ptr: Raw) {
    Arc::decrement_strong_count(ptr.cast::<Target>());
}
unsafe extern "C" fn receive(
    _: Raw,
    ptr: Raw,
    len: usize,
    paths: *const *const c_char,
    flags: *const u32,
    _: *const u64,
) {
    let target = &*ptr.cast::<Target>();
    // Without UseCFTypes the paths are a char** valid only during this call.
    // A batch larger than the journal, or an unrepresentable name, is a gap.
    let wake = target.pending.submit(len, || {
        if paths.is_null() || flags.is_null() {
            None
        } else {
            (0..len)
                .map(|i| {
                    let path = *paths.add(i);
                    if path.is_null() {
                        return None;
                    }
                    Some((
                        CStr::from_ptr(path).to_str().ok()?.to_owned(),
                        *flags.add(i),
                    ))
                })
                .collect()
        }
    });
    if !wake {
        return;
    }
    let _ = target.tx.send(Message::Hints {
        slot: target.slot,
        generation: target.generation,
        pending: target.pending.clone(),
    });
}

pub(super) struct Stream(NonNull<c_void>);
impl Stream {
    pub fn new(path: &str, slot: usize, generation: u64, tx: Sender<Message>) -> Option<Self> {
        let target = Arc::new(Target {
            pending: Arc::default(),
            slot,
            generation,
            tx,
        });
        let mut context = Context {
            version: 0,
            info: Arc::as_ptr(&target).cast_mut().cast(),
            retain,
            release,
            describe: std::ptr::null_mut(),
        };
        let paths = NSArray::from_slice(&[&*NSString::from_str(path)]);
        // FileEvents | WatchRoot | NoDefer, starting at the current generation.
        unsafe {
            let raw = FSEventStreamCreate(
                null(),
                receive,
                &mut context,
                &*paths,
                u64::MAX,
                0.035,
                0x10 | 0x04 | 0x02,
            );
            let stream = NonNull::new(raw)?;
            FSEventStreamSetDispatchQueue(raw, dispatch_get_global_queue(0, 0));
            if FSEventStreamStart(raw) == 0 {
                FSEventStreamInvalidate(raw);
                FSEventStreamRelease(raw);
                return None;
            }
            Some(Self(stream))
        }
    }
}
impl Drop for Stream {
    fn drop(&mut self) {
        unsafe {
            let raw = self.0.as_ptr();
            FSEventStreamStop(raw);
            FSEventStreamInvalidate(raw);
            FSEventStreamRelease(raw);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn backlog_has_one_wakeup_and_resets_on_overflow() {
        let q = Pending::default();
        for i in 0..CAPACITY {
            assert_eq!(
                q.submit(1, || Some(vec![(i.to_string(), i as u32)])),
                i == 0
            );
        }
        let events = q.take().unwrap();
        assert_eq!(events.len(), CAPACITY);
        for (i, (path, flag)) in events.into_iter().enumerate() {
            assert_eq!((path, flag), (i.to_string(), i as u32));
        }
        assert!(q.submit(1, || Some(vec![("new".into(), 0)])));
        assert!(!q.submit(CAPACITY, || unreachable!()));
        for _ in 0..1000 {
            assert!(!q.submit(1, || unreachable!()));
        }
        assert!(q.take().is_none());
        assert!(q.submit(1, || None));
        assert!(q.take().is_none());
        assert!(q.submit(1, || Some(vec![("restored".into(), 0)])));
        assert_eq!(q.take().unwrap().len(), 1);
    }
}
