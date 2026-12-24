//! A selection is a bounded transaction. Native code must recheck the original
//! foreground picker, file and row at every effect. There is deliberately no
//! operation for submitting a dialog or opening a selected file.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum Host {
    Browser,
    Open,
    Save,
    Finder,
}
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Outcome {
    Verified,
    Stale,
    Unsupported,
    Absent,
    View,
    Navigation,
    Disallowed,
    Navigated,
}

#[derive(Copy, Clone, Debug, PartialEq)]
pub enum Operation {
    Expand,
    Ready,
    Direct(f64),
    Navigate,
    Search(f64),
    Revalidate { until: f64, changed_folder: bool },
    Select,
    Readback { allow_reveal: bool },
    ConfirmFolder(f64),
    Wait(f64),
    Timeout(bool),
}
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum Evidence {
    Stale,
    Pending,
    Ready,
    Multiple,
    Found,
    Icon,
    Here,
    Elsewhere,
    Missing,
    Disabled,
    Denied,
    Selected,
    Revealing,
    Visible,
    Confirmed,
}
pub trait Port {
    fn now(&mut self) -> f64;
    fn perform(&mut self, op: Operation) -> Evidence;
}

pub fn choose(host: Host, local_only: bool, port: &mut impl Port) -> Outcome {
    use Evidence::*;
    use Operation as Op;
    use Outcome as End;
    if host == Host::Finder {
        return End::Unsupported;
    }
    if host == Host::Save {
        port.perform(Op::Expand);
    }
    let ready = port.now() + if host == Host::Save { 1.1 } else { 0.55 };
    loop {
        match port.perform(Op::Ready) {
            Ready => break,
            Multiple => return End::Unsupported,
            Pending => {
                port.perform(Op::Wait(0.05));
            }
            _ => return End::Stale,
        }
        if port.now() >= ready {
            return End::View;
        }
    }
    if host == Host::Save {
        return if port.perform(Op::Navigate) == Confirmed
            && port.perform(Op::ConfirmFolder(1.1)) == Confirmed
        {
            End::Navigated
        } else {
            End::Navigation
        };
    }
    let unavailable = |p: &mut dyn Port, reason| {
        if host == Host::Open && p.perform(Op::ConfirmFolder(0.)) == Confirmed {
            End::Navigated
        } else {
            reason
        }
    };
    let direct = port.now() + 0.7;
    let mut hit = port.perform(Op::Direct(direct));
    let other = hit == Elsewhere;
    if other {
        if local_only {
            return End::Absent;
        }
        if port.perform(Op::Navigate) != Confirmed {
            return End::Navigation;
        }
    }
    if !matches!(hit, Found | Icon | Here | Elsewhere) {
        return End::Stale;
    }
    let end = port.now() + 2.7;
    while !matches!(hit, Found | Icon) {
        if port.now() >= end {
            return unavailable(port, End::Absent);
        }
        hit = port.perform(Op::Search(end));
        let wait = match hit {
            Found | Icon => break,
            Missing if other && port.now() + 2.15 < end => 0.06,
            Here => 0.14,
            Elsewhere => 0.07,
            _ => return End::Stale,
        };
        port.perform(Op::Wait(wait));
    }
    if other && hit == Icon {
        port.perform(Op::Wait(0.12));
    }
    match port.perform(Op::Revalidate {
        until: end,
        changed_folder: other,
    }) {
        Disabled => return unavailable(port, End::Disallowed),
        Ready => {}
        _ => return End::Stale,
    }
    match port.perform(Op::Select) {
        Selected => {}
        Denied => return unavailable(port, End::Unsupported),
        _ => return End::Stale,
    }
    let mut revealed = false;
    let until = port.now() + 1.;
    loop {
        let wait = match port.perform(Op::Readback {
            allow_reveal: !revealed,
        }) {
            Visible => return End::Verified,
            Revealing => {
                revealed = true;
                0.06
            }
            Missing => 0.05,
            Pending => 0.06,
            _ => return End::Stale,
        };
        port.perform(Op::Wait(wait));
        if port.now() >= until {
            break;
        }
    }
    port.perform(Op::Timeout(revealed));
    unavailable(port, End::Unsupported)
}

/// Exact ancestry wins. A shared parent deeper than a standard root is the
/// only reason to prefer a menu jump over a standard sidebar shortcut.
#[derive(Debug, PartialEq, Eq, Copy, Clone)]
pub enum Route {
    Descend(usize),
    MenuFirst(usize),
    SidebarFirst,
}
pub fn route(origin: Option<usize>, standard: Option<usize>, shared: Option<usize>) -> Route {
    if let Some(level) = origin {
        return Route::Descend(level);
    }
    match (standard, shared) {
        (None, _) => Route::MenuFirst(0),
        (Some(root), Some(level)) if level > root => Route::MenuFirst(level),
        _ => Route::SidebarFirst,
    }
}
