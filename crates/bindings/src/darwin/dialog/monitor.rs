//! Main-loop owner of the picker lifecycle. Serial AX work never moves
//! AppKit controls or invokes presentation code. Both a new probe and a
//! physical drag can invalidate a queued read without waiting for the OS.
use super::{
    element::{observation, Element},
    session::{Click, Session},
    Probe, State, Window,
};
use crate::darwin::{
    accessibility::foreground, scan::DiskStamp, tree::Folder, workspace::Shortlist,
};
use block2::RcBlock;
use dispatch2::DispatchQueue;
use objc2::{
    rc::{autoreleasepool, Retained},
    MainThreadMarker,
};
use objc2_app_kit::NSScreen;
use objc2_foundation::{NSProcessInfo, NSRunLoop, NSRunLoopCommonModes, NSTimer};
use quick_core::{
    activation::{Host, Scope},
    navigation::Outcome,
    picker::{Action, Event, Observation, Picker, Reply, FALLBACK},
    placement::{self, Rect},
};
use std::{
    cell::{Cell, RefCell},
    ffi::{c_char, CStr},
    ptr::NonNull,
    rc::Rc,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{channel, Sender},
        Arc,
    },
};

/// Only immutable presentation data leaves the coordinator. The Swift window
/// layer cannot access an AX element, choose an arbitrary window or confirm.
#[derive(Clone, Copy)]
#[repr(C)]
pub struct Display {
    host: i32,
    kind: i32,
    bounds: Rect,
    buttons: [Rect; 2],
}

#[repr(C)]
pub struct Resolution {
    stamp: DiskStamp,
    result: u8,
    fresh: bool,
    reject: bool,
    clear: bool,
}

/// Back-end supplied by the desktop at launch. All methods run on the main
/// thread. No network or file I/O is required to query the visible windows.
pub trait Presenter {
    fn dragging(&self) -> bool;
    fn can_show(&self) -> bool;
    fn can_follow(&self) -> bool;
    fn empty(&self) -> bool;
    fn reconcile(&self);
    fn remove(&self);
    fn prepare(&self, target: &Display);
    fn present(&self, target: &Display);
    fn update(&self, target: &Display);
    fn report(&self, result: &Resolution);
}

#[derive(Clone, PartialEq)]
struct Sheet(Element);
// SAFETY: AXUIElement is an immutable, CF-retained identity. On the main
// thread we only compare or release it. All AX operations are serialized
// by the worker, including when a previous transaction has been cancelled.
unsafe impl Send for Sheet {}

struct Snapshot {
    target: Display,
    sheet: Sheet,
    host: Host,
    observed: f64,
}
impl From<&Window> for Snapshot {
    fn from(w: &Window) -> Self {
        Self {
            target: Display {
                host: w.host as i32,
                kind: w.pane.as_ref().map_or(-1, |pane| pane.kind as i32),
                bounds: w.bounds,
                buttons: w.buttons,
            },
            sheet: Sheet(w.sheet.clone()),
            host: w.host,
            observed: w.observed,
        }
    }
}

impl Snapshot {
    fn on_screen(&self, mtm: MainThreadMarker) -> bool {
        let screens = NSScreen::screens(mtm);
        let Some(primary) = screens.firstObject() else {
            return false;
        };
        let top = primary.frame().size.height;
        let convert = |r: Rect| Rect {
            y: top - r.y - r.height,
            ..r
        };
        let visible = screens
            .to_vec()
            .into_iter()
            .map(|screen| {
                let f = screen.visibleFrame();
                Rect {
                    x: f.origin.x,
                    y: f.origin.y,
                    width: f.size.width,
                    height: f.size.height,
                }
            })
            .collect::<Vec<_>>();
        let buttons = self.target.buttons.map(convert);
        // The renderer fits the actual number of cards. One row is sufficient
        // to determine whether any usable display intersects this dialog.
        placement::place(convert(self.target.bounds), &visible, 1, &buttons).is_some()
    }
}

enum Job {
    Read {
        scope: Scope,
        prior: Option<Sheet>,
        known: Shortlist,
    },
    Choose {
        sheet: Sheet,
        click: Click,
        local: bool,
    },
}
struct Ticket {
    pid: i32,
    revision: u64,
    current: Arc<AtomicBool>,
}
impl Ticket {
    fn valid(&self) -> bool {
        self.current.load(Ordering::Acquire)
    }
}

enum Finished {
    Observed(Result<Snapshot, State>),
    Chosen(Outcome, Option<DiskStamp>, bool),
}

fn worker(diagnostics: bool) -> Option<Sender<(Ticket, Job)>> {
    let (tx, rx) = channel::<(Ticket, Job)>();
    std::thread::Builder::new()
        .name("QuickAttach dialogs".into())
        .spawn(move || {
            let mut session = Session::default();
            for (ticket, job) in rx {
                if !ticket.valid() {
                    continue;
                }
                let result = autoreleasepool(|_| match job {
                    Job::Read {
                        scope,
                        prior,
                        known,
                    } => {
                        let sample = session.observe(
                            ticket.pid,
                            scope,
                            prior.as_ref().map(|s| &s.0),
                            || ticket.valid(),
                            |p| known.contains(p),
                        );
                        if !ticket.valid() {
                            return None;
                        }
                        let value = match sample {
                            Ok(window) => {
                                session.log(
                                    diagnostics,
                                    match window.host {
                                        Host::Finder => "finder-window",
                                        Host::Save => "system-save-panel",
                                        _ => "system-open-panel",
                                    },
                                );
                                let snapshot = Snapshot::from(&window);
                                session.remember(Some(window));
                                Ok(snapshot)
                            }
                            Err(state) => {
                                if state != State::Transitioning {
                                    session.remember(None);
                                }
                                session.log(
                                    diagnostics,
                                    if state == State::Transitioning {
                                        "awaiting-controls"
                                    } else {
                                        "no-open-panel"
                                    },
                                );
                                Err(state)
                            }
                        };
                        Some(Finished::Observed(value))
                    }
                    Job::Choose {
                        sheet,
                        click,
                        local,
                    } => {
                        let (outcome, stamp, changed) =
                            session.choose(ticket.pid, &sheet.0, &click, local, || ticket.valid());
                        Some(Finished::Chosen(outcome, stamp, changed))
                    }
                });
                if let Some(result) = result.filter(|_| ticket.valid()) {
                    DispatchQueue::main().exec_async(move || {
                        with_monitor(|service| service.finish(ticket, result));
                    });
                }
            }
        })
        .ok()?;
    Some(tx)
}

#[derive(Default)]
struct Timer(RefCell<Option<Retained<NSTimer>>>);
impl Timer {
    fn cancel(&self) {
        if let Some(timer) = self.0.take() {
            timer.invalidate();
        }
    }
    fn active(&self) -> bool {
        self.0.borrow().as_ref().is_some_and(|t| t.isValid())
    }
    fn schedule(&self, delay: f64, repeating: bool, callback: impl Fn(&Monitor) + 'static) {
        self.cancel();
        let block = RcBlock::new(move |_: NonNull<NSTimer>| {
            with_monitor(&callback);
        });
        // Only the main run loop receives this block. No controls are
        // retained by a timer, even while a native tracking loop is active.
        unsafe {
            let t =
                NSTimer::timerWithTimeInterval_repeats_block(delay.max(0.001), repeating, &block);
            NSRunLoop::mainRunLoop().addTimer_forMode(&t, NSRunLoopCommonModes);
            self.0.replace(Some(t));
        }
    }
}
impl Drop for Timer {
    fn drop(&mut self) {
        self.cancel();
    }
}

struct Monitor {
    mtm: MainThreadMarker,
    view: Box<dyn Presenter>,
    scope: Cell<Scope>,
    diagnostics: bool,
    pilot: bool,
    state: RefCell<Picker>,
    process: Cell<i32>,
    observer: RefCell<Option<observation::Observer>>,
    current: RefCell<Option<Snapshot>>,
    suppressed: RefCell<Option<Sheet>>,
    lease: RefCell<Arc<AtomicBool>>,
    worker: RefCell<Option<Sender<(Ticket, Job)>>>,
    fallback: Timer,
    follow: Timer,
    timeout: Timer,
    recovery: Timer,
}

thread_local! {
    static MONITOR:RefCell<Option<Rc<Monitor>>>=const{RefCell::new(None)};
}

fn with_monitor<R: Default>(action: impl FnOnce(&Monitor) -> R) -> R {
    let owner = MONITOR.with(|slot| slot.borrow().clone());
    owner.as_deref().map(action).unwrap_or_default()
}

pub fn monitor(
    mtm: MainThreadMarker,
    view: impl Presenter + 'static,
    pilot: bool,
    diagnostics: bool,
) {
    let service = Monitor {
        mtm,
        view: Box::new(view),
        scope: Cell::new(Scope::Off),
        diagnostics,
        pilot,
        state: RefCell::default(),
        process: Cell::new(0),
        observer: RefCell::default(),
        current: RefCell::default(),
        suppressed: RefCell::default(),
        lease: RefCell::default(),
        worker: RefCell::default(),
        fallback: Timer::default(),
        follow: Timer::default(),
        timeout: Timer::default(),
        recovery: Timer::default(),
    };
    MONITOR.with(|slot| slot.replace(Some(Rc::new(service))));
}

pub fn dispose_monitor() {
    let service = MONITOR.with(|slot| slot.take());
    if let Some(service) = service {
        service.stop();
    }
}

/// Change the effective observation scope after trust or preferences change.
/// Revoke the old lease even when the same process is in both scopes.
pub fn configure_monitor(scope: Scope) {
    with_monitor(|m| {
        if m.scope.get() == scope {
            m.recover();
            return;
        }
        m.stop();
        m.scope.set(scope);
        if scope != Scope::Off {
            m.sync(true);
        }
    });
}

pub fn workspace_event(space: bool, recheck: bool) {
    with_monitor(|m| {
        if m.scope.get() == Scope::Off {
            return;
        }
        if space {
            m.hide();
        }
        m.sync(true);
        if recheck {
            m.recovery.schedule(0.12, false, Monitor::recover);
        }
    });
}

fn now() -> f64 {
    NSProcessInfo::processInfo().systemUptime()
}

impl Monitor {
    fn log(&self, code: &str) {
        if self.diagnostics {
            println!("QuickAttach {code}");
        }
    }
    fn step(&self, event: Event) -> Reply {
        self.state.borrow_mut().step(event, now())
    }
    fn revision(&self) -> u64 {
        self.state.borrow().revision()
    }
    fn foreground(&self) -> i32 {
        if self.scope.get() == Scope::Off || !Probe::trusted() {
            return 0;
        }
        foreground(self.scope.get()).map_or(0, |front| front.pid)
    }
    fn recover(&self) {
        if self.scope.get() == Scope::Off {
            return;
        }
        if self.foreground() != self.process.get()
            || (self.process.get() != 0 && !self.fallback.active())
        {
            self.sync(true);
        }
    }
    fn invalidate(&self) {
        self.lease.borrow().store(false, Ordering::Release);
        self.timeout.cancel();
        self.follow.cancel();
    }
    fn discard(&self) {
        self.invalidate();
        self.current.take();
        self.view.remove();
    }
    fn hide(&self) {
        self.step(Event::Reset);
        self.discard();
    }
    fn stop(&self) {
        self.scope.set(Scope::Off);
        self.observer.take();
        self.fallback.cancel();
        self.recovery.cancel();
        self.process.set(0);
        self.suppressed.take();
        self.hide();
        self.worker.take();
    }
    fn change_process(&self, pid: i32) {
        self.observer.take();
        self.fallback.cancel();
        self.hide();
        self.process.set(pid);
        if pid == 0 {
            return;
        }
        if self.scope.get() != Scope::All && self.view.empty() {
            self.view.reconcile();
        }
        let callback = Rc::new(move |raw| {
            with_monitor(|m| {
                if m.process.get() != pid {
                    return;
                }
                if let Some(destroyed) = unsafe { Element::borrowed(raw) } {
                    let match_dismissed = m
                        .suppressed
                        .borrow()
                        .as_ref()
                        .is_some_and(|sheet| sheet.0 == destroyed);
                    if match_dismissed {
                        m.suppressed.take();
                    }
                }
                m.sync(true);
            })
        });
        self.observer
            .replace(unsafe { observation::listen(pid, callback) });
    }
    fn retry(&self, delay: Option<f64>) {
        if let Some(seconds) = delay {
            let revision = self.revision();
            self.follow.schedule(seconds, false, move |m| {
                if revision == m.revision() {
                    m.sync(false)
                }
            });
        }
    }
    fn send(&self, job: Job) -> bool {
        self.invalidate();
        let current = Arc::new(AtomicBool::new(true));
        self.lease.replace(current.clone());
        let revision = self.revision();
        let choosing = matches!(job, Job::Choose { .. });
        let ticket = Ticket {
            pid: self.process.get(),
            revision,
            current,
        };
        if self.worker.borrow().is_none() {
            self.worker.replace(worker(self.diagnostics));
        }
        let posted = self
            .worker
            .borrow()
            .as_ref()
            .is_some_and(|sender| sender.send((ticket, job)).is_ok());
        if !posted {
            self.worker.take();
            self.hide();
            return false;
        }
        self.timeout
            .schedule(if choosing { 16. } else { 1.8 }, false, move |m| {
                if revision != m.revision() {
                    return;
                }
                m.hide();
                m.log(if choosing {
                    "selection-timeout"
                } else {
                    "probe-timeout"
                });
                if choosing {
                    m.sync(false);
                }
            });
        true
    }
    fn sync(&self, signal: bool) {
        if self.scope.get() == Scope::Off || self.view.dragging() {
            return;
        }
        let pid = self.foreground();
        if pid != self.process.get() {
            self.change_process(pid);
        }
        if pid != 0 && !self.fallback.active() {
            self.fallback.schedule(FALLBACK, true, |m| m.sync(false));
        }
        if pid == 0 || !self.view.can_show() {
            let p = self.state.borrow();
            let attached =
                p.visible() || p.waiting() || p.reading() || p.choosing() || self.follow.active();
            drop(p);
            if attached {
                self.hide();
            }
            return;
        }
        let reply = self.step(Event::Poll { signal });
        self.retry(reply.retry);
        if reply.action == Action::Read {
            let prior = self.current.borrow().as_ref().map(|s| s.sheet.clone());
            let known = if self.scope.get() == Scope::All {
                Shortlist::default()
            } else {
                Shortlist::latest()
            };
            self.send(Job::Read {
                scope: self.scope.get(),
                prior,
                known,
            });
        }
    }
    fn finish(&self, ticket: Ticket, result: Finished) {
        if !ticket.valid() || self.revision() != ticket.revision {
            return;
        }
        self.timeout.cancel();
        if self.foreground() != ticket.pid || !self.view.can_show() {
            self.hide();
            return;
        }
        match result {
            Finished::Observed(Ok(next)) => self.observe(next),
            Finished::Observed(Err(state)) => {
                if state == State::Closed {
                    self.suppressed.take();
                }
                let step = self.step(Event::Sample(Observation::Missing {
                    transitioning: state == State::Transitioning,
                }));
                if step.detach {
                    self.discard();
                }
                self.retry(step.retry);
            }
            Finished::Chosen(result, stamp, changed) => {
                let step = self.step(Event::Finished {
                    changed,
                    verified: result == Outcome::Verified,
                    stale: result == Outcome::Stale,
                    disallowed: result == Outcome::Disallowed,
                });
                if step.reconcile {
                    self.view.reconcile();
                }
                self.view.report(&Resolution {
                    stamp: stamp.unwrap_or_default(),
                    fresh: stamp.is_some(),
                    result: result as u8,
                    reject: step.action == Action::Reject,
                    clear: step.action == Action::Clear,
                });
                self.sync(false);
            }
        }
    }
    fn observe(&self, next: Snapshot) {
        let previous = self.current.borrow();
        let same = previous
            .as_ref()
            .is_some_and(|prior| prior.host == next.host && prior.sheet == next.sheet);
        drop(previous);
        let suppressed = self.suppressed.borrow().as_ref() == Some(&next.sheet);
        let sample = if next.host == Host::Finder && !self.view.can_follow() {
            Observation::Blocked
        } else if suppressed {
            Observation::Suppressed
        } else {
            self.suppressed.take();
            Observation::Target {
                same,
                safari: next.host == Host::Safari,
                observed: next.observed,
                on_screen: (same && self.state.borrow().visible()) || next.on_screen(self.mtm),
            }
        };
        let step = self.step(Event::Sample(sample));
        if step.detach {
            self.discard();
        }
        if step.reconcile {
            self.view.reconcile();
        }
        let display = next.target;
        if matches!(
            step.action,
            Action::Update | Action::Prepare | Action::Present
        ) {
            self.current.replace(Some(next));
        }
        let revision = self.revision();
        match step.action {
            Action::Update => self.view.update(&display),
            Action::Prepare => {
                self.view.prepare(&display);
                self.log("settling");
            }
            Action::Present => self.view.present(&display),
            _ => {}
        }
        if revision == self.revision() {
            self.retry(step.retry);
        }
    }
}

#[no_mangle]
pub extern "C" fn qa_suggestions_hide(dismissed: bool) {
    with_monitor(|m| {
        if dismissed {
            m.suppressed
                .replace(m.current.borrow().as_ref().map(|w| w.sheet.clone()));
        }
        m.hide();
    })
}
#[no_mangle]
pub extern "C" fn qa_suggestions_refresh() {
    with_monitor(|m| m.sync(false))
}
#[no_mangle]
pub extern "C" fn qa_suggestions_busy() -> bool {
    with_monitor(|m| m.state.borrow().choosing())
}
#[no_mangle]
pub extern "C" fn qa_suggestions_attached() -> bool {
    with_monitor(|m| {
        let p = m.state.borrow();
        p.visible() || p.waiting() || p.choosing()
    })
}
#[no_mangle]
pub extern "C" fn qa_suggestions_start_drag() -> bool {
    with_monitor(|m| {
        if m.step(Event::StartDrag).action != Action::Drag {
            return false;
        }
        m.invalidate();
        true
    })
}
#[no_mangle]
pub extern "C" fn qa_suggestions_end_drag() {
    with_monitor(|m| {
        m.step(Event::EndDrag);
        m.sync(true);
    });
}
#[no_mangle]
pub extern "C" fn qa_suggestions_displayed() {
    with_monitor(|m| {
        m.step(Event::Presented);
    });
}
/// # Safety
/// Synchronous on the main thread. Retain the file's original directory
/// and copy just the bound name before queuing the worker transaction.
#[no_mangle]
pub(in crate::darwin) unsafe extern "C" fn qa_suggestions_select(
    folder: *const Folder,
    name: *const c_char,
    stamp: DiskStamp,
    temporary: bool,
) -> bool {
    if folder.is_null() || name.is_null() {
        return false;
    }
    with_monitor(|m| {
        let Some(sheet) = m.current.borrow().as_ref().map(|s| s.sheet.clone()) else {
            return false;
        };
        if !m.view.can_show()
            || m.process.get() != m.foreground()
            || m.step(Event::Select).action != Action::Choose
        {
            return false;
        }
        Arc::increment_strong_count(folder);
        let click = Click {
            folder: Arc::from_raw(folder),
            name: CStr::from_ptr(name).to_owned(),
            stamp,
            temporary,
        };
        m.send(Job::Choose {
            sheet,
            click,
            local: m.pilot,
        })
    })
}
