//! Logical points, positive Y upwards. Hosts normalize their coordinate system
//! and supply the usable work areas and dialog buttons.
#[repr(C)]
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl Rect {
    fn right(self) -> f64 {
        self.x + self.width
    }
    fn top(self) -> f64 {
        self.y + self.height
    }
    fn middle(self) -> f64 {
        self.y + self.height * 0.5
    }
    fn overlaps(self, other: Rect) -> bool {
        self.x < other.right()
            && other.x < self.right()
            && self.y < other.top()
            && other.y < self.top()
    }
    fn overlap_area(self, other: Rect) -> f64 {
        let w = self.right().min(other.right()) - self.x.max(other.x);
        let h = self.top().min(other.top()) - self.y.max(other.y);
        w.max(0.0) * h.max(0.0)
    }
    fn valid(self) -> bool {
        self.width > 0.0
            && self.height > 0.0
            && self.x.is_finite()
            && self.y.is_finite()
            && self.top().is_finite()
            && self.right().is_finite()
    }
}

#[derive(Clone, Copy, Debug)]
pub struct Placement {
    pub frame: Rect,
    pub horizontal: bool,
    pub alternate: Option<Rect>,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Metrics {
    pub visible: usize,
    pub step: f64,
    pub fixed: f64,
}

pub const METRICS: Metrics = Metrics {
    visible: 5,
    step: 56.0,
    fixed: 44.0,
};
const GAP: f64 = 10.0;

/// Match the screen with the largest intersection. First display wins exact
/// ties, avoiding a jump while a window straddles a display boundary.
fn best_screen(sheet: Rect, visible: &[Rect]) -> Option<Rect> {
    if !sheet.valid() {
        return None;
    }
    let mut best = 0.;
    let mut screen = None;
    for area in visible.iter().copied().filter(|r| r.valid()) {
        let overlap = area.overlap_area(sheet);
        if overlap > best {
            best = overlap;
            screen = Some(area);
        }
    }
    screen
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Direction {
    Up = 1,
    Down,
    Left,
    Right,
}

pub const GUIDE_WIDTH: f64 = 416.;
pub const GUIDE_HEIGHT: f64 = 72.;

/// Place the access strip beside System Settings. If no edge has room, keep
/// the list's bottom buttons reachable in a maximized window.
pub fn access_guide(window: Rect, visible: &[Rect]) -> Option<(Rect, Direction)> {
    use Direction::*;
    let screen = best_screen(window, visible)?;
    let (width, height) = (GUIDE_WIDTH, GUIDE_HEIGHT);
    if screen.width < width || screen.height < height {
        return None;
    }
    let place = |x, y, dir| {
        Some((
            Rect {
                x,
                y,
                width,
                height,
            },
            dir,
        ))
    };
    let x = (window.x + window.width * 0.65 - width / 2.)
        .floor()
        .clamp(screen.x, (screen.right() - width).max(screen.x));
    let lower = window.y - GAP - height;
    if lower >= screen.y {
        return place(x, lower, Up);
    }
    if window.top() + GAP + height <= screen.top() {
        return place(x, window.top() + GAP, Down);
    }
    let y = (window.middle() - height / 2.)
        .floor()
        .clamp(screen.y, (screen.top() - height).max(screen.y));
    if window.right() + GAP + width <= screen.right() {
        return place(window.right() + GAP, y, Left);
    }
    if window.x - GAP - width >= screen.x {
        return place(window.x - GAP - width, y, Right);
    }
    place(
        x,
        (window.y.max(screen.y) + 66.).min(screen.top() - height),
        Up,
    )
}

pub fn place(sheet: Rect, visible: &[Rect], total: usize, controls: &[Rect]) -> Option<Placement> {
    if total == 0 || !sheet.valid() {
        return None;
    }
    let count = total.min(METRICS.visible) as f64;
    let screen = best_screen(sheet, visible)?;
    let left = sheet.x - screen.x;
    let right = screen.right() - sheet.right();
    let below = sheet.y - screen.y;
    let above = screen.top() - sheet.top();
    let natural = METRICS.fixed + count * METRICS.step;

    // Avoid flipping sides on tiny movements of the dialog.
    let prefer_right = right >= 300.0 + GAP || right + 12.0 >= left;
    for on_right in [prefer_right, !prefer_right] {
        let available = if on_right { right } else { left };
        let width = (available - GAP).floor().min(300.0);
        if width < 180.0 {
            continue;
        }
        let height = natural.min(screen.height);
        let x = if on_right {
            sheet.right() + GAP
        } else {
            sheet.x - GAP - width
        };
        let y = (screen.top() - height).min(screen.y.max(sheet.top() - height));
        return Some(Placement {
            frame: Rect {
                x,
                y,
                width,
                height,
            },
            horizontal: false,
            alternate: None,
        });
    }

    let height = 98.0;
    let width = screen.width.min((count * 206.0 + 14.0).max(540.0));
    if above.max(below) >= height + GAP && width >= (count * 154.0 + 14.0).max(540.0) {
        let center = sheet.x + sheet.width * 0.5;
        let x = (screen.right() - width).min(screen.x.max((center - width * 0.5).floor()));
        let y = if below >= above {
            sheet.y - height - GAP
        } else {
            sheet.top() + GAP
        };
        return Some(Placement {
            frame: Rect {
                x,
                y,
                width,
                height,
            },
            horizontal: true,
            alternate: None,
        });
    }

    // Keep the toolbar and action buttons accessible on a maximized picker.
    let width = (screen.width - 16.0).min(208.0);
    let minimum = (METRICS.step + METRICS.fixed).min(screen.height - 16.0);
    if width <= 0.0 || minimum <= 0.0 {
        return None;
    }
    let mut bottom = (screen.y + 8.0).max(sheet.y + 88.0);
    let mut top = (screen.top() - 8.0).min(sheet.top() - 68.0);
    for button in controls {
        if !button.overlaps(sheet) || !button.overlaps(screen) {
            continue;
        }
        if button.middle() < screen.middle() {
            bottom = bottom.max(button.top() + GAP);
        } else {
            top = top.min(button.y - GAP);
        }
    }
    bottom = bottom.min(screen.top() - 8.0 - minimum);
    top = top.max(bottom + minimum);
    let slots = ((top - bottom - METRICS.fixed) / METRICS.step)
        .floor()
        .max(1.0);
    let height = natural
        .min(top - bottom)
        .min(METRICS.fixed + slots * METRICS.step);
    let panel = |right| Rect {
        x: if right {
            screen.right() - 8.0 - width
        } else {
            screen.x + 8.0
        },
        y: top - height,
        width,
        height,
    };
    Some(Placement {
        frame: panel(prefer_right),
        horizontal: false,
        alternate: Some(panel(!prefer_right)),
    })
}
