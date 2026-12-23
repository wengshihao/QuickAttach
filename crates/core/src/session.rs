//! A deliberately closed gate: a host adapter must prove every capability afresh.
#[derive(Default, Debug, PartialEq, Eq, Clone, Copy)]
pub enum Phase {
    #[default]
    Idle,
    Observing,
    Attached,
    Interacting,
    Manual,
}
#[derive(Default, Debug, PartialEq, Eq, Clone, Copy)]
pub struct Token {
    pub dialog: u64,
    pub revision: u64,
}
#[derive(Default, Debug)]
pub struct Session {
    pub phase: Phase,
    token: Token,
    suppressed: Option<u64>,
    trusted: bool,
}
#[derive(Debug, Default, Clone, Copy)]
pub struct Evidence {
    pub standard_file_open: bool,
    pub approved_host: bool,
    pub foreground: bool,
    pub fits: bool,
    pub identity: bool,
}
impl Session {
    pub fn trust(&mut self, enabled: bool) {
        self.trusted = enabled;
        self.invalidate();
        self.token.dialog = 0;
    }
    pub fn invalidate(&mut self) {
        self.token.revision += 1;
        self.phase = if self.trusted {
            Phase::Observing
        } else {
            Phase::Idle
        };
    }
    pub fn observe(&mut self, dialog: u64, e: Evidence) -> Option<Token> {
        if self.phase == Phase::Manual {
            return None;
        }
        if !self.trusted
            || !e.standard_file_open
            || !e.approved_host
            || !e.foreground
            || !e.fits
            || !e.identity
            || dialog == 0
            || self.suppressed == Some(dialog)
        {
            self.invalidate();
            return None;
        }
        if self.token.dialog != dialog || self.phase == Phase::Observing {
            self.invalidate();
            self.token.dialog = dialog;
            self.phase = Phase::Attached;
        }
        Some(self.token)
    }
    pub fn manual(&mut self) {
        self.invalidate();
        self.phase = Phase::Manual;
    }
    pub fn enter(&mut self, t: Token) -> bool {
        if self.phase != Phase::Attached || self.token != t {
            return false;
        }
        self.phase = Phase::Interacting;
        true
    }
    pub fn close(&mut self) {
        if matches!(self.phase, Phase::Attached | Phase::Interacting) {
            self.suppressed = Some(self.token.dialog)
        }
        self.invalidate();
    }
    pub fn accepts(&self, t: Token) -> bool {
        self.trusted && self.phase == Phase::Interacting && self.token == t
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum Outcome {
    Shown,
    Intent,
    DragStarted,
    Cancelled,
    Accepted,
    VerifiedSelection,
    Fallback,
    Unknown,
}
#[derive(Debug)]
pub struct Feedback<'a> {
    pub session: Token,
    pub id: Option<&'a str>,
    pub outcome: Outcome,
}
