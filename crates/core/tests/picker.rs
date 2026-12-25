use quick_core::{
    navigation::{
        choose, route, Evidence, Evidence::*, Host, Operation as Op, Outcome, Port, Route,
    },
    picker::{Action, Event, Observation, Picker, RETRIES, SETTLE},
};
fn target(t: f64, same: bool, safari: bool) -> Event {
    Event::Sample(Observation::Target {
        same,
        safari,
        on_screen: true,
        observed: t,
    })
}
const POLL: Event = Event::Poll { signal: false };

#[test]
fn safari_waits_for_same_window_even_if_front_window_changes() {
    let mut p = Picker::default();
    assert_eq!(p.step(POLL, 0.).action, Action::Read);
    let first = p.step(target(0., false, true), 0.);
    assert!(first.reconcile && p.waiting());
    assert_eq!((first.action, first.retry), (Action::Prepare, Some(SETTLE)));
    assert_eq!(p.step(POLL, 0.2).action, Action::None);
    p.step(POLL, 0.4);
    assert_eq!(
        p.step(target(0.4, false, true), 0.4).action,
        Action::Prepare
    );
    p.step(POLL, 0.8);
    let stable = p.step(target(0.8, true, true), 0.8);
    assert_eq!(stable.action, Action::Present);
    assert!(!stable.reconcile && p.visible());
    p.step(POLL, 1.);
    p.step(Event::Poll { signal: true }, 1.);
    let refresh = p.step(target(1., true, true), 1.);
    assert_eq!(
        (refresh.action, refresh.retry),
        (Action::Update, Some(RETRIES[0]))
    );
    p.step(POLL, 1.1);
    let next = p.step(target(1.1, false, false), 1.1);
    assert!(next.detach && next.reconcile && next.action == Action::Present);
    p.step(POLL, 1.2);
    assert!(p.step(Event::Sample(Observation::Blocked), 1.2).detach);
    assert!(!p.visible());
}
#[test]
fn late_results_cannot_resurrect_or_confirm_a_retired_panel() {
    let mut p = Picker::default();
    let finished = Event::Finished {
        changed: false,
        verified: true,
        disallowed: false,
        stale: false,
    };
    p.step(Event::Presented, 0.);
    p.step(POLL, 0.);
    let reading = p.revision();
    assert_eq!(p.step(Event::Select, 0.).action, Action::Choose);
    assert_ne!(reading, p.revision());
    let ticket = p.revision();
    assert_eq!(p.step(target(0., true, false), 0.).action, Action::None);
    assert_eq!(p.step(POLL, 0.).action, Action::None);
    assert_eq!(p.step(Event::Select, 0.).action, Action::None);
    assert!(p.step(Event::Reset, 1.).detach);
    assert_ne!(ticket, p.revision());
    assert_eq!(p.step(finished, 2.).action, Action::None);
    assert!(!p.visible());
    p.step(Event::Presented, 3.);
    for (changed, verified, disallowed, stale, expected) in [
        (true, false, false, true, Action::Reject),
        (false, false, true, false, Action::Reject),
        (false, false, false, true, Action::Clear),
        (false, true, false, false, Action::Report),
    ] {
        p.step(Event::Select, 4.);
        let out = p.step(
            Event::Finished {
                changed,
                verified,
                disallowed,
                stale,
            },
            5.,
        );
        assert_eq!(out.action, expected);
        assert_eq!(out.reconcile, changed);
    }
}
#[test]
fn transitional_probes_have_a_finite_retry_budget() {
    let mut p = Picker::default();
    for delay in RETRIES.into_iter().map(Some).chain([None]) {
        p.step(POLL, 0.);
        let response = p.step(
            Event::Sample(Observation::Missing {
                transitioning: true,
            }),
            0.,
        );
        assert_eq!(response.retry, delay);
    }
    p.step(POLL, 1.);
    assert_eq!(
        p.step(Event::Sample(Observation::Suppressed), 1.).action,
        Action::None
    );
    assert!(!p.visible());
}

#[derive(Default)]
struct Dialog {
    time: f64,
    log: Vec<Op>,
    script: std::collections::VecDeque<Evidence>,
}
impl Port for Dialog {
    fn now(&mut self) -> f64 {
        self.time
    }
    fn perform(&mut self, op: Op) -> Evidence {
        self.log.push(op);
        match op {
            Op::Wait(t) => {
                self.time += t;
                Pending
            }
            Op::Timeout(_) => Pending,
            _ => self
                .script
                .pop_front()
                .expect("unexpected native operation"),
        }
    }
}
fn run(host: Host, local: bool, script: &[Evidence], result: Outcome) -> Vec<Op> {
    let mut d = Dialog {
        script: script.to_vec().into(),
        ..Default::default()
    };
    assert_eq!(choose(host, local, &mut d), result);
    assert!(d.script.is_empty());
    d.log
}

#[test]
fn cross_directory_icons_require_positive_readback_and_only_one_reveal() {
    let log = run(
        Host::Browser,
        false,
        &[
            Pending, Ready, Elsewhere, Confirmed, Missing, Icon, Ready, Selected, Revealing,
            Pending, Visible,
        ],
        Outcome::Verified,
    );
    assert!(log.contains(&Op::Wait(0.12)));
    assert!(log.iter().any(|op| matches!(
        op,
        Op::Revalidate {
            changed_folder: true,
            ..
        }
    )));
    let readbacks = log
        .iter()
        .filter_map(|op| {
            if let Op::Readback { allow_reveal } = op {
                Some(*allow_reveal)
            } else {
                None
            }
        })
        .collect::<Vec<_>>();
    assert_eq!(readbacks, [true, false, false]);
    let mut slow = vec![Ready, Found, Ready, Selected, Revealing];
    slow.extend([Pending; 16]);
    let log = run(Host::Browser, false, &slow, Outcome::Unsupported);
    assert_eq!(log.last(), Some(&Op::Timeout(true)));
}
#[test]
fn selection_permissions_and_folder_only_modes_are_preserved() {
    assert_eq!(
        run(
            Host::Save,
            false,
            &[Pending, Ready, Confirmed, Confirmed],
            Outcome::Navigated
        ),
        [Op::Expand, Op::Ready, Op::Navigate, Op::ConfirmFolder(1.1)]
    );
    assert!(run(Host::Finder, false, &[], Outcome::Unsupported).is_empty());
    run(Host::Browser, false, &[Multiple], Outcome::Unsupported);
    run(Host::Browser, true, &[Ready, Elsewhere], Outcome::Absent);
    run(Host::Browser, false, &[Ready, Found, Stale], Outcome::Stale);
    run(
        Host::Browser,
        false,
        &[Ready, Found, Disabled],
        Outcome::Disallowed,
    );
    run(
        Host::Open,
        false,
        &[Ready, Found, Disabled, Confirmed],
        Outcome::Navigated,
    );
    run(
        Host::Open,
        false,
        &[Ready, Found, Ready, Denied, Missing],
        Outcome::Unsupported,
    );
    assert_eq!(route(Some(2), Some(3), Some(4)), Route::Descend(2));
    assert_eq!(route(None, Some(3), Some(4)), Route::MenuFirst(4));
    assert_eq!(route(None, Some(3), Some(2)), Route::SidebarFirst);
    assert_eq!(route(None, None, None), Route::MenuFirst(0));
}

#[test]
fn drag_retires_the_probe_without_ever_selecting_or_reporting_success() {
    let mut p = Picker::default();
    assert_eq!(p.step(Event::StartDrag, 0.).action, Action::None);
    p.step(Event::Presented, 0.);
    p.step(POLL, 1.);
    let stale = p.revision();
    assert_eq!(p.step(Event::StartDrag, 1.1).action, Action::Drag);
    assert_ne!(p.revision(), stale);
    for event in [
        POLL,
        Event::Select,
        Event::StartDrag,
        target(1.2, true, false),
        Event::Finished {
            changed: false,
            verified: true,
            disallowed: false,
            stale: false,
        },
    ] {
        assert_eq!(p.step(event, 1.2).action, Action::None);
        assert!(p.choosing() && p.visible());
    }
    assert_eq!(p.step(Event::EndDrag, 1.3).action, Action::None);
    assert!(p.visible() && !p.choosing());
    assert_eq!(p.step(POLL, 1.4).action, Action::Read);
    p.step(Event::StartDrag, 1.5);
    p.step(Event::Reset, 1.6);
    p.step(Event::EndDrag, 1.7);
    assert!(!p.visible() && !p.choosing());
}
