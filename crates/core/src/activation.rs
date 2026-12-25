//! Product scope is a preference, not permission to inspect another process.
//! Keep these separate so migrations, setup and restored access use one policy.
#[repr(u8)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Host {
    Safari,
    Chrome,
    Application,
    Save,
    Finder,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Scope {
    All,
    BothBrowsers,
    Safari,
    Chrome,
    Off,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Access {
    Off,
    Pending,
    Restore,
    Active,
}

impl Scope {
    pub fn restored(stored: Option<&str>, safari: bool, chrome: bool) -> Self {
        match stored {
            Some("allApps") => Self::All,
            Some("browsers") => Self::BothBrowsers,
            Some("safariOnly") => Self::Safari,
            Some("chromeOnly") => Self::Chrome,
            Some(_) => Self::Off,
            None => match (safari, chrome) {
                (true, true) => Self::BothBrowsers,
                (true, false) => Self::Safari,
                (false, true) => Self::Chrome,
                (false, false) => Self::Off,
            },
        }
    }

    pub fn key(self) -> &'static str {
        match self {
            Self::All => "allApps",
            Self::BothBrowsers => "browsers",
            Self::Safari => "safariOnly",
            Self::Chrome => "chromeOnly",
            Self::Off => "off",
        }
    }

    pub fn includes(self, host: Host) -> bool {
        match self {
            Self::All => true,
            Self::BothBrowsers => matches!(host, Host::Safari | Host::Chrome),
            Self::Safari => host == Host::Safari,
            Self::Chrome => host == Host::Chrome,
            Self::Off => false,
        }
    }

    pub fn permission(self, trusted: bool, previously_trusted: bool) -> Access {
        match (self, trusted, previously_trusted) {
            (Self::Off, _, _) => Access::Off,
            (_, true, _) => Access::Active,
            (_, false, true) => Access::Restore,
            _ => Access::Pending,
        }
    }

    /// In unconstrained scope browsers use the common file dialog path.
    /// A restricted browser must be positively identified before observing.
    pub fn resolve(self, known: Option<Host>) -> Option<Host> {
        match (self, known) {
            (Self::All, Some(Host::Finder)) => Some(Host::Finder),
            (Self::All, _) => Some(Host::Application),
            (_, Some(host)) if self.includes(host) => Some(host),
            _ => None,
        }
    }
}

pub fn can_attach(
    enabled: Option<bool>,
    attached: bool,
    has_selection: bool,
    verified: bool,
) -> bool {
    match enabled {
        Some(false) => true,
        Some(true) => has_selection && (attached || verified),
        None => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn explicit_scope_wins_and_unknown_preferences_fail_closed() {
        for scope in [
            Scope::All,
            Scope::BothBrowsers,
            Scope::Chrome,
            Scope::Safari,
            Scope::Off,
        ] {
            assert_eq!(Scope::restored(Some(scope.key()), true, true), scope);
        }
        assert_eq!(Scope::restored(None, false, true), Scope::Chrome);
        assert_eq!(Scope::restored(None, false, false), Scope::Off);
        assert_eq!(Scope::restored(Some("future"), true, true), Scope::Off);
        assert_eq!(
            Scope::All.resolve(Some(Host::Safari)),
            Some(Host::Application)
        );
        assert_eq!(Scope::All.resolve(Some(Host::Finder)), Some(Host::Finder));
        assert_eq!(Scope::BothBrowsers.resolve(None), None);
        assert_eq!(Scope::Chrome.resolve(Some(Host::Safari)), None);
    }
    #[test]
    fn neither_prior_access_nor_checked_preferences_grant_permission() {
        assert_eq!(Scope::Off.permission(true, true), Access::Off);
        assert_eq!(Scope::BothBrowsers.permission(false, true), Access::Restore);
        assert_eq!(Scope::All.permission(false, false), Access::Pending);
        assert_eq!(Scope::All.permission(true, false), Access::Active);
        assert!(!can_attach(None, true, true, true));
        assert!(!can_attach(Some(true), false, true, false));
        assert!(can_attach(Some(true), false, true, true));
        assert!(can_attach(Some(false), false, false, false));
    }
}
