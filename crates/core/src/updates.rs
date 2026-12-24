//! Timers and presentation policy only. Before offering a release the host
//! must verify the signed manifest, version, build and platform compatibility.
pub const REMINDER: f64 = 86400.;
const INTERVAL: f64 = 3600.;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Offer {
    Hidden,
    Badge,
    Immediate,
    WhenIdle,
}

#[derive(Clone, Copy, Default)]
pub struct Preferences {
    pub automatic: bool,
    pub manual: bool,
    pub skipped: i64,
    pub deferred: i64,
    pub remaining: f64,
}
impl Preferences {
    /// Manual checks always show an available version. Skipped builds remain
    /// hidden from the badge even when the manual check presents that build.
    pub fn evaluate(self, build: i64) -> Offer {
        if self.manual {
            return Offer::Immediate;
        }
        if build == self.skipped {
            return Offer::Hidden;
        }
        if !self.automatic || (build == self.deferred && (0.0..=REMINDER).contains(&self.remaining))
        {
            return Offer::Badge;
        }
        Offer::WhenIdle
    }
}

pub fn next_check(elapsed: Option<f64>, failures: u32) -> f64 {
    if failures != 0 {
        return (600. * (1u32 << (failures - 1).min(3)) as f64).min(INTERVAL);
    }
    match elapsed {
        Some(t) if t >= 0. => (INTERVAL - t).max(45.),
        _ => 45.,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn later_applies_only_to_one_build_and_one_day() {
        let mut pref = Preferences {
            automatic: true,
            deferred: 10,
            remaining: REMINDER,
            ..Default::default()
        };
        assert_eq!(pref.evaluate(10), Offer::Badge);
        assert_eq!(pref.evaluate(11), Offer::WhenIdle);
        pref.remaining = REMINDER + 1.;
        assert_eq!(pref.evaluate(10), Offer::WhenIdle);
        pref.skipped = 10;
        assert_eq!(pref.evaluate(10), Offer::Hidden);
        pref.manual = true;
        assert_eq!(pref.evaluate(10), Offer::Immediate);
    }
    #[test]
    fn clock_adjustment_and_exponential_backoff() {
        assert_eq!(next_check(None, 0), 45.);
        assert_eq!(next_check(Some(-1.), 0), 45.);
        assert_eq!(next_check(Some(600.), 0), 3000.);
        assert_eq!(
            [1, 2, 3, 4, u32::MAX].map(|n| next_check(None, n)),
            [600., 1200., 2400., 3600., 3600.]
        );
    }
}
