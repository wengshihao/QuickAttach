//! Synchronous host boundary. All callbacks borrow one call's context. They
//! must not re-enter the same library or retain slices, pointers or callbacks.
use crate::portable::input;
use quick_core::{
    index::{Identity, Sample, Selection, RECENT_LIMIT},
    runtime::{Effect, Library, Signal, Step},
    snapshot::{Edit, Metadata},
};
use std::ffi::c_void;

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct Command {
    ticket: u64,
    delay: f64,
    reserve: usize,
    effect: u8,
    publish: u8,
    full: u8,
    shallow: u8,
    incremental: u8,
    open_ready: u8,
}
fn command(lib: &Library, step: Step) -> Command {
    Command {
        ticket: lib.ticket(),
        delay: step.delay,
        reserve: lib.reserve,
        effect: match step.effect {
            Effect::None => 1,
            Effect::Read => 2,
            Effect::Verify => 3,
            Effect::Audit => 4,
        },
        publish: step.publish as u8,
        full: lib.full() as u8,
        shallow: lib.shallow() as u8,
        incremental: lib.incremental() as u8,
        open_ready: lib.publish_on_open() as u8,
    }
}

#[no_mangle]
pub extern "C" fn qa_library_create() -> *mut Library {
    Box::into_raw(Box::default())
}
/// # Safety
/// Destroy one exclusively owned handle once, after all calls have returned.
#[no_mangle]
pub unsafe extern "C" fn qa_library_destroy(lib: *mut Library) {
    if !lib.is_null() {
        drop(Box::from_raw(lib));
    }
}

/// # Safety
/// Pass the live library exclusively. Timings use a monotonic clock in seconds.
#[no_mangle]
pub unsafe extern "C" fn qa_drive(lib: *mut Library, event: u8, now: f64) -> Command {
    let Some(lib) = lib.as_mut() else {
        return Command::default();
    };
    let step = match event {
        0 => Step::default(),
        1 => lib.request(Signal::Prime, now),
        2 => lib.request(Signal::Reset, now),
        3 => lib.request(Signal::Event, now),
        4 => lib.request(Signal::Reconcile, now),
        5 => lib.request(Signal::Audit, now),
        6 => lib.sampled(true),
        7 => lib.sampled(false),
        _ => return Command::default(),
    };
    command(lib, step)
}
/// # Safety
/// Pass a live shared handle without concurrent mutation.
#[no_mangle]
pub unsafe extern "C" fn qa_audit_delay(lib: *const Library, now: f64, active: u8) -> f64 {
    lib.as_ref()
        .and_then(|lib| lib.audit_delay(now, active != 0))
        .unwrap_or(-1.)
}

type Review = unsafe extern "C" fn(*mut c_void, Selection, isize) -> u8;
type Inspect = unsafe extern "C" fn(*mut c_void, usize, isize, *mut Sample);
/// # Safety
/// The identity slices and context live through all callbacks. Never re-enter
/// the library from a callback. Native slots refer to the original slices.
#[no_mangle]
pub unsafe extern "C" fn qa_settle(
    lib: *mut Library,
    before: *const Identity,
    before_count: usize,
    after: *const Identity,
    after_count: usize,
    sources: usize,
    now: i64,
    uptime: Option<unsafe extern "C" fn() -> f64>,
    context: *mut c_void,
    inspect: Option<Inspect>,
    visit: Option<Review>,
) -> Command {
    let (Some(_), Some(before), Some(after), Some(inspect), Some(visit), Some(uptime)) = (
        lib.as_ref(),
        input(before, before_count),
        input(after, after_count),
        inspect,
        visit,
        uptime,
    ) else {
        return Command::default();
    };
    std::panic::catch_unwind(|| {
        let lib = &mut *lib;
        let cycle = lib.observe(
            before,
            after,
            sources,
            now,
            |i, old| {
                let mut sample = Sample::default();
                inspect(context, i, old.map_or(-1, |i| i as isize), &mut sample);
                sample
            },
            |row, old| visit(context, *row, old.map_or(-1, |i| i as isize)) != 0,
        );
        let step = lib.completed(cycle, uptime());
        command(lib, step)
    })
    .unwrap_or_default()
}

#[repr(C)]
pub struct Pick {
    slot: usize,
    revision: u64,
    recent: i64,
    score: f64,
    conflict: u64,
    observed: u8,
    pinned: u8,
}

type Describe = unsafe extern "C" fn(*mut c_void, usize, isize, *mut Metadata);
/// # Safety
/// The edit replaces start..end of the preceding frame with count identities.
/// The host must keep its context and both native frames alive through this
/// call and provide capacity writable picks. Outputs contain no pointers.
#[no_mangle]
pub unsafe extern "C" fn qa_publish(
    lib: *mut Library,
    start: usize,
    end: usize,
    ids: *const Identity,
    count: usize,
    session: u64,
    now: i64,
    context: *mut c_void,
    describe: Option<Describe>,
    out: *mut Pick,
    capacity: usize,
) -> isize {
    if lib.is_null() || out.is_null() || capacity < RECENT_LIMIT {
        return -1;
    }
    let (Some(replacement), Some(describe)) = (input(ids, count), describe) else {
        return -1;
    };
    std::panic::catch_unwind(|| {
        let frame = &mut (*lib).catalog;
        if !frame.apply(
            Edit {
                start,
                end,
                replacement,
            },
            now,
            |i, old| {
                let mut value = Metadata::default();
                describe(context, i, old.map_or(-1, |i| i as isize), &mut value);
                value
            },
        ) {
            return -1;
        }
        let rows = frame.picks(session, now);
        for (i, row) in rows.iter().enumerate() {
            out.add(i).write(Pick {
                slot: row.slot,
                revision: row.revision,
                recent: row.recent,
                score: row.score,
                conflict: row.conflict.and_then(|g| g.parse().ok()).unwrap_or(0),
                observed: row.observed as u8,
                pinned: row.pinned as u8,
            });
        }
        rows.len() as isize
    })
    .unwrap_or(-1)
}

/// # Safety
/// Pass an exclusive live handle. Drop only publication state, retaining the
/// source pool, ticket and timers so the next frame can be replayed in full.
#[no_mangle]
pub unsafe extern "C" fn qa_discard_frame(lib: *mut Library) {
    if let Some(lib) = lib.as_mut() {
        lib.catalog = Default::default();
    }
}
