//! A serial state machine for a single foreground picker. Window identity,
//! eligibility, and screen bounds come from the host. No OS handles cross.
pub const RETRIES: [f64; 3] = [0.045, 0.09, 0.16];
pub const SETTLE: f64 = 0.320;
pub const FALLBACK: f64 = 0.380;
#[derive(Default, Debug, Copy, Clone, PartialEq)]
enum Work {
    #[default]
    Idle,
    Reading {
        signal: bool,
        changed: bool,
    },
    Choosing,
    Dragging,
}
#[derive(Default, Debug, Copy, Clone, PartialEq)]
enum Surface {
    #[default]
    None,
    Waiting(f64),
    Visible,
}

#[derive(Default)]
pub struct Picker {
    revision: u64,
    surface: Surface,
    work: Work,
    retry: usize,
    transitioning: bool,
}

#[derive(Debug, Clone, Copy)]
pub enum Observation {
    Missing {
        transitioning: bool,
    },
    Blocked,
    Suppressed,
    Target {
        same: bool,
        safari: bool,
        on_screen: bool,
        observed: f64,
    },
}

#[derive(Debug, Clone, Copy)]
pub enum Event {
    Reset,
    Poll {
        signal: bool,
    },
    Sample(Observation),
    Presented,
    Select,
    StartDrag,
    EndDrag,
    Finished {
        changed: bool,
        verified: bool,
        disallowed: bool,
        stale: bool,
    },
}
#[derive(Debug, Copy, Clone, PartialEq, Default)]
pub enum Action {
    #[default]
    None,
    Read,
    Prepare,
    Present,
    Update,
    Choose,
    Drag,
    Reject,
    Clear,
    Report,
}
#[derive(Default, Debug)]
pub struct Reply {
    pub action: Action,
    pub detach: bool,
    pub reconcile: bool,
    pub retry: Option<f64>,
}
impl Picker {
    pub fn revision(&self) -> u64 {
        self.revision
    }
    pub fn reading(&self) -> bool {
        matches!(self.work, Work::Reading { .. })
    }
    pub fn choosing(&self) -> bool {
        matches!(self.work, Work::Choosing | Work::Dragging)
    }
    pub fn visible(&self) -> bool {
        self.surface == Surface::Visible
    }
    pub fn waiting(&self) -> bool {
        matches!(self.surface, Surface::Waiting(_))
    }
    fn reset(&mut self) {
        *self = Self {
            revision: self.revision.wrapping_add(1),
            ..Self::default()
        };
    }
    pub fn step(&mut self, event: Event, now: f64) -> Reply {
        let mut out = Reply::default();
        match event {
            Event::Reset => {
                self.reset();
                out.detach = true;
            }
            Event::Presented => {
                self.surface = Surface::Visible;
            }
            Event::Poll { signal } => {
                match &mut self.work {
                    Work::Choosing | Work::Dragging => return out,
                    Work::Reading { changed, .. } => {
                        *changed |= signal;
                        return out;
                    }
                    Work::Idle => {}
                }
                if let Surface::Waiting(deadline) = self.surface {
                    if now < deadline {
                        out.retry = Some(deadline - now);
                        return out;
                    }
                }
                self.revision = self.revision.wrapping_add(1);
                self.work = Work::Reading {
                    signal,
                    changed: false,
                };
                out.action = Action::Read;
            }
            Event::Sample(observation) => {
                let Work::Reading { signal, changed } = self.work else {
                    return out;
                };
                self.work = Work::Idle;
                if let Observation::Missing { transitioning } = observation {
                    let pending = self.waiting();
                    if self.visible() || pending {
                        self.reset();
                        out.detach = true;
                    }
                    let entered = transitioning && !self.transitioning;
                    self.transitioning = transitioning;
                    if (signal
                        || changed
                        || pending
                        || entered
                        || (transitioning && self.retry > 0))
                        && self.retry < RETRIES.len()
                    {
                        out.retry = Some(RETRIES[self.retry]);
                        self.retry += 1;
                    } else {
                        self.retry = 0;
                    }
                    return out;
                }
                self.transitioning = false;
                self.retry = 0;
                match observation {
                    Observation::Blocked => {
                        if self.visible() {
                            self.reset();
                            out.detach = true;
                        }
                    }
                    Observation::Target {
                        same,
                        safari,
                        on_screen,
                        observed,
                    } => {
                        if self.visible() && !same {
                            self.reset();
                            out.detach = true;
                        }
                        if self.visible() {
                            out.action = Action::Update;
                        } else if !on_screen {
                            if self.waiting() {
                                self.reset();
                                out.detach = true;
                            }
                        } else {
                            out.reconcile = !self.waiting() || !same;
                            let settled =
                                matches!(self.surface,Surface::Waiting(t) if same && observed>=t);
                            if safari && !settled {
                                let end = observed + SETTLE;
                                self.surface = Surface::Waiting(end);
                                out.action = Action::Prepare;
                                out.retry = Some((end - now).max(0.));
                            } else {
                                self.surface = Surface::Visible;
                                out.action = Action::Present;
                            }
                        }
                    }
                    Observation::Suppressed | Observation::Missing { .. } => {}
                }
                if changed && self.visible() {
                    out.retry = Some(RETRIES[0]);
                }
            }
            // A drag invalidates a pending observation and preserves the
            // current surface. Only a click can enter the selection path.
            Event::StartDrag if self.visible() && !self.choosing() => {
                self.revision = self.revision.wrapping_add(1);
                self.work = Work::Dragging;
                out.action = Action::Drag;
            }
            Event::EndDrag if self.work == Work::Dragging => {
                self.work = Work::Idle;
            }
            Event::Select if self.visible() && !self.choosing() => {
                self.revision = self.revision.wrapping_add(1);
                self.work = Work::Choosing;
                out.action = Action::Choose;
            }
            Event::Finished {
                changed,
                verified,
                disallowed,
                stale,
            } if self.work == Work::Choosing => {
                self.work = Work::Idle;
                out.reconcile = changed;
                out.action = if disallowed || (changed && !verified) {
                    Action::Reject
                } else if stale {
                    Action::Clear
                } else {
                    Action::Report
                };
            }
            _ => {}
        }
        out
    }
}
