//! A directory walk is a sequence of verified, one-level transitions. The
//! platform owns all URLs, native controls, capability checks and action names.
//! The engine has no operation to invoke the dialog's default button.
use crate::navigation::{route, Route};

#[derive(Debug, Clone, Copy)]
pub struct Destination {
    pub count: usize,
    pub current: Option<usize>,
    pub standard: Option<usize>,
    pub common: Option<usize>,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Status {
    Stale,
    Transition,
    NotListed,
    Entered,
}

pub trait Directories {
    fn now(&mut self) -> f64;
    fn menu(&mut self, minimum: usize) -> Option<usize>;
    fn sidebar(&mut self) -> Option<usize>;
    fn prepare(&mut self, level: usize) -> bool;
    fn enter(&mut self, level: usize, until: f64) -> Status;
    fn confirm(&mut self, level: usize) -> Status;
    fn wait(&mut self, seconds: f64);
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Result {
    Completed,
    NoAnchor,
    Missing,
    Unconfirmed,
    Invalidated,
}

impl Destination {
    fn anchor(&self, port: &mut impl Directories) -> Option<usize> {
        // Never try a second anchor after an action has started. A timeout
        // may only mean the old native control has ceased to exist.
        let level = match route(self.current, self.standard, self.common) {
            Route::Descend(i) => i,
            Route::MenuFirst(minimum) => match port.menu(minimum) {
                Some(i) if i >= minimum => i,
                Some(_) => return None,
                None => port.sidebar()?,
            },
            Route::SidebarFirst => port.sidebar().or_else(|| port.menu(0))?,
        };
        (level < self.count).then_some(level)
    }

    pub fn walk(&self, port: &mut impl Directories) -> Result {
        if !(1..=64).contains(&self.count)
            || [self.current, self.standard, self.common]
                .into_iter()
                .flatten()
                .any(|i| i >= self.count)
        {
            return Result::Invalidated;
        }
        let Some(start) = self.anchor(port) else {
            return Result::NoAnchor;
        };
        let deadline = port.now() + 10.;
        for level in start..self.count - 1 {
            if !port.prepare(level) {
                return Result::Invalidated;
            }
            let until = (port.now() + 2.7).min(deadline);
            loop {
                if port.now() >= until {
                    return Result::Missing;
                }
                match port.enter(level, until) {
                    Status::Stale => return Result::Invalidated,
                    Status::Transition => port.wait(0.05),
                    Status::NotListed => port.wait(0.06),
                    Status::Entered => break,
                }
            }
            // An ambiguous response may indicate that the old control was
            // destroyed by a successful transition. Never issue "enter" twice.
            let until = deadline.min(until.max(port.now() + 0.6));
            loop {
                if port.now() >= until {
                    return Result::Unconfirmed;
                }
                match port.confirm(level) {
                    Status::Entered => break,
                    Status::Stale => return Result::Invalidated,
                    Status::Transition | Status::NotListed => port.wait(0.055),
                }
            }
        }
        Result::Completed
    }
}

/// The host maps a URL to an exact level or a label to its set of plausible
/// levels. A label is admissible only if unique at this particular depth.
/// An unrelated URL can never be downgraded into a label-only match.
#[repr(C)]
#[derive(Default, Copy, Clone, Debug)]
pub struct OptionRow {
    pub labels: u64,
    pub exact: i32,
}
pub fn anchor(rows: &[OptionRow], count: usize) -> Option<(usize, usize)> {
    if !(1..=64).contains(&count) {
        return None;
    }
    let mut seen = 0;
    let mut ambiguous = 0;
    let mut exact = 0;
    for row in rows {
        if row.exact == -1 {
            ambiguous |= seen & row.labels;
            seen |= row.labels;
        } else if (0..count as i32).contains(&row.exact) {
            exact |= 1u64 << row.exact;
        }
    }
    let all = (exact | (seen & !ambiguous)) & (u64::MAX >> (64 - count));
    let level = 63usize.checked_sub(all.leading_zeros() as usize)?;
    let mask = 1u64 << level;
    let index = rows.iter().position(|row| {
        if exact & mask != 0 {
            row.exact == level as i32
        } else {
            row.exact == -1 && row.labels & mask != 0
        }
    })?;
    Some((index, level))
}
