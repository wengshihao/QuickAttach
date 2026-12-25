//! File-dialog search: a row handle is valid only in the most recent native
//! page. A name without a verified local URL may justify scrolling, never a
//! selection or an open action. No platform strings or handles cross this API.

const VISIBLE: usize = 80;
const PAGE: usize = 48;
const REVEAL_WINDOW: f64 = 0.5;
const REACQUIRE_DELAY: f64 = 0.045;

#[derive(PartialEq, Eq, Debug, Copy, Clone)]
pub enum Evidence {
    Unrelated,
    SameParent,
    Exact,
    OffscreenName,
}

pub trait View {
    fn now(&self) -> f64;
    /// Discard old handles and fetch the currently visible rows.
    fn visible(&mut self, limit: usize) -> Option<usize>;
    /// Verify that the same application is still in front before paging.
    fn page(&mut self, start: usize, limit: usize) -> Option<usize>;
    /// None means that this search lost its lease.
    fn inspect(&mut self, index: usize, allow_name: bool) -> Option<Evidence>;
    /// Scroll only after verifying the sheet, pane and prior selection.
    fn reveal(&mut self, index: usize) -> bool;
    fn reacquire(&mut self, delay: f64) -> bool;
}

#[derive(Default, Debug, PartialEq, Eq)]
pub struct Match {
    pub row: Option<usize>,
    pub here: bool,
}

struct Query<'a, V> {
    view: &'a mut V,
    deadline: f64,
    here: bool,
}

impl<V: View> Query<'_, V> {
    fn visible(&mut self) -> Option<Option<usize>> {
        let count = self.view.visible(VISIBLE)?;
        for i in 0..count {
            if !self.live() {
                return None;
            }
            match self.view.inspect(i, false)? {
                Evidence::Exact => return Some(Some(i)),
                Evidence::SameParent => self.here = true,
                Evidence::Unrelated | Evidence::OffscreenName => (),
            }
        }
        Some(None)
    }

    fn live(&self) -> bool {
        self.view.now() < self.deadline
    }

    fn reveal(&mut self, index: usize) -> Option<usize> {
        if !self.live() || !self.view.reveal(index) {
            return None;
        }
        self.deadline = self.deadline.min(self.view.now() + REVEAL_WINDOW);
        // Once the viewport moves, the original index and handles are stale.
        // Never issue a second scroll on a timeout or a failed readback.
        while self.live() {
            let delay = (self.deadline - self.view.now()).min(REACQUIRE_DELAY);
            if delay <= 0. || !self.view.reacquire(delay) || !self.live() {
                return None;
            }
            if let Some(i) = self.visible()? {
                return Some(i);
            }
        }
        None
    }

    fn find(&mut self, extended: bool) -> Option<usize> {
        if !self.live() {
            return None;
        }
        if let Some(i) = self.visible()? {
            return Some(i);
        }
        if !extended || !self.here {
            return None;
        }
        let mut offset = 0;
        while self.live() {
            let count = self.view.page(offset, PAGE)?;
            if count == 0 {
                break;
            }
            for i in 0..count {
                if !self.live() {
                    return None;
                }
                match self.view.inspect(i, true)? {
                    Evidence::Exact => return Some(i),
                    Evidence::OffscreenName => return self.reveal(i),
                    Evidence::SameParent | Evidence::Unrelated => (),
                }
            }
            // Remote icon groups may yield far fewer than PAGE rows.
            offset = offset.checked_add(count)?;
        }
        None
    }
}

pub fn locate(view: &mut impl View, deadline: f64, extended: bool) -> Match {
    if !deadline.is_finite() {
        return Match::default();
    }
    let mut query = Query {
        view,
        deadline,
        here: false,
    };
    let row = query.find(extended);
    Match {
        row,
        here: query.here || row.is_some(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::VecDeque;
    use Evidence::*;

    #[derive(Default)]
    struct Dialog {
        now: f64,
        initial: Vec<Evidence>,
        contents: Vec<Evidence>,
        reread: VecDeque<Vec<Evidence>>,
        shown: Vec<Evidence>,
        offsets: Vec<usize>,
        scrolled: Vec<usize>,
        cancelled: bool,
    }
    impl View for Dialog {
        fn now(&self) -> f64 {
            self.now
        }
        fn visible(&mut self, _: usize) -> Option<usize> {
            self.shown = std::mem::take(&mut self.initial);
            Some(self.shown.len())
        }
        fn page(&mut self, start: usize, _: usize) -> Option<usize> {
            self.offsets.push(start);
            self.shown = self.contents.iter().skip(start).take(3).copied().collect();
            Some(self.shown.len())
        }
        fn inspect(&mut self, index: usize, _: bool) -> Option<Evidence> {
            self.now += 0.001;
            (!self.cancelled).then_some(self.shown[index])
        }
        fn reveal(&mut self, index: usize) -> bool {
            self.scrolled.push(index);
            true
        }
        fn reacquire(&mut self, delay: f64) -> bool {
            self.now += delay;
            self.initial = self.reread.pop_front().unwrap_or_default();
            true
        }
    }

    #[test]
    fn visible_rows_are_enough_and_a_foreign_folder_cannot_trigger_scroll() {
        for (initial, row) in [
            (vec![Unrelated, Exact], Some(1)),
            (vec![OffscreenName], None),
        ] {
            let mut view = Dialog {
                initial,
                contents: vec![OffscreenName],
                ..Default::default()
            };
            assert_eq!(
                locate(&mut view, 1., true),
                Match {
                    row,
                    here: row.is_some()
                }
            );
            assert!(view.offsets.is_empty() && view.scrolled.is_empty());
        }
    }

    #[test]
    fn short_pages_advance_by_actual_length_and_scroll_replaces_row_handles() {
        let mut view = Dialog {
            initial: vec![SameParent],
            contents: vec![Unrelated; 302],
            reread: [vec![], vec![SameParent, Exact]].into(),
            ..Default::default()
        };
        view.contents.push(OffscreenName);
        let found = locate(&mut view, 2., true);
        assert_eq!(view.offsets, (0..=300).step_by(3).collect::<Vec<_>>());
        assert_eq!(view.scrolled, [2]);
        assert_eq!(found.row, Some(1));
        assert_eq!(view.shown[found.row.unwrap()], Exact);
    }

    #[test]
    fn no_extended_search_after_cancellation_or_a_visible_only_request() {
        for cancelled in [false, true] {
            let mut view = Dialog {
                initial: vec![SameParent],
                contents: vec![Exact],
                cancelled,
                ..Default::default()
            };
            let hit = locate(&mut view, 1., cancelled);
            assert_eq!(
                hit,
                Match {
                    here: !cancelled,
                    row: None
                }
            );
            assert!(view.offsets.is_empty());
        }
    }

    #[test]
    fn a_matching_name_alone_never_verifies_a_file_or_repeats_a_scroll() {
        for deadline in [0.01, 5.] {
            let mut view = Dialog {
                initial: vec![SameParent],
                contents: vec![OffscreenName, Exact],
                reread: [vec![OffscreenName]].into(),
                ..Default::default()
            };
            assert_eq!(
                locate(&mut view, deadline, true),
                Match {
                    row: None,
                    here: true
                }
            );
            assert_eq!(view.scrolled, [0]);
            assert!(view.now <= deadline.min(0.503));
        }
    }
}
