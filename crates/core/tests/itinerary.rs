use quick_core::itinerary::{anchor, Destination, Directories, OptionRow, Result, Status};
use std::collections::VecDeque;

#[derive(Default)]
struct Picker {
    time: f64,
    sidebar: Option<usize>,
    menu: Option<usize>,
    minimum: Vec<usize>,
    sidebar_reads: usize,
    entered: Vec<usize>,
    confirmations: Vec<usize>,
    prepared: Vec<usize>,
    enter_results: VecDeque<Status>,
    observations: VecDeque<Status>,
    missing: bool,
    invalidate: Option<usize>,
}

impl Directories for Picker {
    fn now(&mut self) -> f64 {
        self.time
    }
    fn menu(&mut self, minimum: usize) -> Option<usize> {
        self.minimum.push(minimum);
        self.menu
    }
    fn sidebar(&mut self) -> Option<usize> {
        self.sidebar_reads += 1;
        self.sidebar
    }
    fn prepare(&mut self, level: usize) -> bool {
        self.prepared.push(level);
        self.invalidate != Some(level)
    }
    fn enter(&mut self, level: usize, until: f64) -> Status {
        assert!(until > self.time);
        assert_eq!(Some(&level), self.prepared.last());
        if self.missing {
            return Status::NotListed;
        }
        let result = self.enter_results.pop_front().unwrap_or(Status::Entered);
        if result == Status::Entered {
            self.entered.push(level);
        }
        result
    }
    fn confirm(&mut self, level: usize) -> Status {
        self.confirmations.push(level);
        assert_eq!(Some(&level), self.entered.last());
        self.observations.pop_front().unwrap_or(Status::Entered)
    }
    fn wait(&mut self, seconds: f64) {
        self.time += seconds;
    }
}

fn path() -> Destination {
    Destination {
        count: 6,
        current: None,
        standard: None,
        common: None,
    }
}

#[test]
fn exact_url_beats_label_and_ambiguous_or_unrelated_rows_cannot_win() {
    let label = |labels| OptionRow { labels, exact: -1 };
    let exact = |exact| OptionRow { labels: 0, exact };
    assert_eq!(anchor(&[label(4), exact(2)], 4), Some((1, 2)));
    assert_eq!(anchor(&[label(4), label(4), exact(1)], 4), Some((2, 1)));
    assert_eq!(anchor(&[label(6), label(4)], 4), Some((0, 1)));
    assert_eq!(anchor(&[label(8), label(8)], 4), None);
    assert_eq!(
        anchor(
            &[OptionRow {
                labels: 8,
                exact: -2
            }],
            4
        ),
        None
    );
    assert_eq!(anchor(&[label(1 << 63)], 64), Some((0, 63)));
    assert_eq!(anchor(&[label(1 << 63)], 63), None);
    assert_eq!(anchor(&[exact(0)], 0), None);
    assert_eq!(anchor(&[exact(0)], 65), None);
}

#[test]
fn sibling_directory_not_in_recent_menu_falls_back_to_verified_root() {
    let mut picker = Picker {
        sidebar: Some(2),
        enter_results: [Status::NotListed, Status::Transition].into(),
        observations: [Status::Transition, Status::Transition].into(),
        ..Default::default()
    };
    assert_eq!(path().walk(&mut picker), Result::Completed);
    assert_eq!(picker.minimum, [0]);
    assert_eq!(picker.sidebar_reads, 1);
    assert_eq!(picker.prepared, [2, 3, 4]);
    assert_eq!(picker.entered, [2, 3, 4]);
    assert_eq!(picker.confirmations, [2, 2, 2, 3, 4]);
}

#[test]
fn deep_common_directory_before_sidebar_and_no_click_when_already_there() {
    let mut picker = Picker {
        menu: Some(4),
        sidebar: Some(1),
        ..Default::default()
    };
    let mut dest = Destination {
        standard: Some(1),
        common: Some(3),
        ..path()
    };
    assert_eq!(dest.walk(&mut picker), Result::Completed);
    assert_eq!(picker.minimum, [3]);
    assert_eq!(picker.sidebar_reads, 0);
    assert_eq!(picker.entered, [4]);
    dest.current = Some(5);
    assert_eq!(dest.walk(&mut picker), Result::Completed);
    assert_eq!(picker.minimum, [3]);
    assert_eq!(picker.entered, [4]);
}

#[test]
fn stale_sheet_identity_loss_and_timeout_never_repeat_a_folder_action() {
    let dest = Destination {
        current: Some(1),
        ..path()
    };
    for (status, expected) in [
        (Status::Transition, Result::Unconfirmed),
        (Status::Stale, Result::Invalidated),
    ] {
        let mut picker = Picker {
            observations: vec![status; 100].into(),
            ..Default::default()
        };
        assert_eq!(dest.walk(&mut picker), expected);
        assert_eq!(picker.entered, [1]);
        assert!(picker.time < 2.8);
    }
    let mut picker = Picker {
        invalidate: Some(2),
        ..Default::default()
    };
    assert_eq!(dest.walk(&mut picker), Result::Invalidated);
    assert_eq!(picker.entered, [1]);
    let mut picker = Picker {
        missing: true,
        ..Default::default()
    };
    assert_eq!(dest.walk(&mut picker), Result::Missing);
    assert!(picker.entered.is_empty());
    assert!(picker.time >= 2.7 && picker.time < 2.8);
}
