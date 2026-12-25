use quick_core::picker::{Action, Event, Observation, Picker, FALLBACK, RETRIES, SETTLE};

#[repr(C)]
pub struct Input {
    now: f64,
    observed: f64,
    event: u8,
    signal: u8,
    transitioning: u8,
    same: u8,
    safari: u8,
    on_screen: u8,
    changed: u8,
    verified: u8,
    disallowed: u8,
    stale: u8,
}
#[repr(C)]
#[derive(Default)]
pub struct Output {
    revision: u64,
    retry: f64,
    action: u8,
    detach: u8,
    reconcile: u8,
    reading: u8,
    choosing: u8,
    visible: u8,
    waiting: u8,
}
#[no_mangle]
pub extern "C" fn qa_picker_create() -> *mut Picker {
    Box::into_raw(Box::default())
}
/// # Safety
/// Release the uniquely owned handle exactly once.
#[no_mangle]
pub unsafe extern "C" fn qa_picker_destroy(p: *mut Picker) {
    if !p.is_null() {
        drop(Box::from_raw(p));
    }
}
/// # Safety
/// Only the main thread may use its live picker handle.
#[no_mangle]
pub unsafe extern "C" fn qa_picker_step(p: *mut Picker, i: Input) -> Output {
    let Some(p) = p.as_mut() else {
        return Output {
            retry: -1.,
            ..Default::default()
        };
    };
    let event = match i.event {
        1 => Event::Poll {
            signal: i.signal != 0,
        },
        2 => Event::Sample(Observation::Missing {
            transitioning: i.transitioning != 0,
        }),
        3 => Event::Sample(Observation::Blocked),
        4 => Event::Sample(Observation::Suppressed),
        5 => Event::Sample(Observation::Target {
            same: i.same != 0,
            safari: i.safari != 0,
            on_screen: i.on_screen != 0,
            observed: i.observed,
        }),
        6 => Event::Presented,
        7 => Event::Select,
        8 => Event::Finished {
            changed: i.changed != 0,
            verified: i.verified != 0,
            disallowed: i.disallowed != 0,
            stale: i.stale != 0,
        },
        9 => Event::StartDrag,
        10 => Event::EndDrag,
        _ => Event::Reset,
    };
    let step = p.step(event, i.now);
    let action = match step.action {
        Action::None => 0,
        Action::Read => 1,
        Action::Prepare => 2,
        Action::Present => 3,
        Action::Update => 4,
        Action::Choose => 5,
        Action::Reject => 6,
        Action::Clear => 7,
        Action::Report => 8,
        Action::Drag => 9,
    };
    Output {
        revision: p.revision(),
        retry: step.retry.unwrap_or(-1.),
        action,
        detach: step.detach as u8,
        reconcile: step.reconcile as u8,
        reading: p.reading() as u8,
        choosing: p.choosing() as u8,
        visible: p.visible() as u8,
        waiting: p.waiting() as u8,
    }
}
#[repr(C)]
pub struct Timing {
    fallback: f64,
    settle: f64,
    first: f64,
    second: f64,
    third: f64,
}
#[no_mangle]
pub extern "C" fn qa_picker_timing() -> Timing {
    Timing {
        fallback: FALLBACK,
        settle: SETTLE,
        first: RETRIES[0],
        second: RETRIES[1],
        third: RETRIES[2],
    }
}
