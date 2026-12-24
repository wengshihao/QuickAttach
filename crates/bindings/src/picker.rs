use quick_core::navigation::{self, Evidence, Host, Operation, Outcome, Port, Route};
use quick_core::picker::{Action, Event, Observation, Picker, FALLBACK, RETRIES, SETTLE};
use std::ffi::c_void;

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

type Perform = unsafe extern "C" fn(*mut c_void, i32, f64, i32) -> i32;
type Clock = unsafe extern "C" fn() -> f64;
struct Adapter {
    context: *mut c_void,
    perform: Perform,
    clock: Clock,
}
impl Port for Adapter {
    fn now(&mut self) -> f64 {
        unsafe { (self.clock)() }
    }
    fn perform(&mut self, op: Operation) -> Evidence {
        use Operation::*;
        let (action, arg, flag) = match op {
            Expand => (0, 0., false),
            Ready => (1, 0., false),
            Direct(end) => (2, end, false),
            Navigate => (3, 0., false),
            Search(end) => (4, end, false),
            Revalidate {
                until,
                changed_folder,
            } => (5, until, changed_folder),
            Select => (6, 0., false),
            Readback { allow_reveal } => (7, 0., allow_reveal),
            ConfirmFolder(wait) => (8, wait, false),
            Wait(wait) => (9, wait, false),
            Timeout(show) => (10, 0., show),
        };
        match unsafe { (self.perform)(self.context, action, arg, i32::from(flag)) } {
            1 => Evidence::Pending,
            2 => Evidence::Ready,
            3 => Evidence::Multiple,
            4 => Evidence::Found,
            5 => Evidence::Icon,
            6 => Evidence::Here,
            7 => Evidence::Elsewhere,
            8 => Evidence::Missing,
            9 => Evidence::Disabled,
            10 => Evidence::Denied,
            11 => Evidence::Selected,
            12 => Evidence::Revealing,
            13 => Evidence::Visible,
            14 => Evidence::Confirmed,
            _ => Evidence::Stale,
        }
    }
}
/// # Safety
/// Both callbacks and their exclusive context must live until return. The
/// clock is monotonic. Operations run synchronously on the caller's worker.
#[no_mangle]
pub unsafe extern "C" fn qa_choose(
    host: i32,
    local_only: i32,
    context: *mut c_void,
    perform: Option<Perform>,
    clock: Option<Clock>,
) -> i32 {
    let (Some(perform), Some(clock)) = (perform, clock) else {
        return Outcome::Stale as i32;
    };
    let host = match host {
        0 => Host::Browser,
        1 => Host::Open,
        2 => Host::Save,
        _ => Host::Finder,
    };
    navigation::choose(
        host,
        local_only != 0,
        &mut Adapter {
            context,
            perform,
            clock,
        },
    ) as i32
}
#[repr(C)]
pub struct Plan {
    level: usize,
    via: i32,
}
#[no_mangle]
pub extern "C" fn qa_route(current: isize, standard: isize, shared: isize) -> Plan {
    match navigation::route(
        current.try_into().ok(),
        standard.try_into().ok(),
        shared.try_into().ok(),
    ) {
        Route::Descend(level) => Plan { level, via: 0 },
        Route::MenuFirst(level) => Plan { level, via: 1 },
        Route::SidebarFirst => Plan { level: 0, via: 2 },
    }
}
