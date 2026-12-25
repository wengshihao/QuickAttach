//! Shared behavior of the floating list and the picker attachment. Coordinates
//! are in logical points, not pixels. The host owns window and control identity.
use crate::placement::METRICS;

#[derive(Debug, Copy, Clone, PartialEq, Eq)]
pub enum Key {
    Home,
    End,
    PageUp,
    PageDown,
    Up,
    Down,
    Number(usize),
}

#[derive(Debug, Copy, Clone, Default, PartialEq, Eq)]
pub struct Movement {
    pub select: Option<usize>,
    pub scroll: Option<usize>,
}

/// Numbers are relative to the *visible* page. When the selection is off
/// screen the arrow keys enter the viewport at the appropriate end.
pub fn navigate(count: usize, position: f64, selection: Option<usize>, key: Key) -> Movement {
    let page = METRICS.visible;
    if count == 0 {
        return Movement::default();
    }
    let first = (position.round() as usize).min(count.saturating_sub(page));
    let last = (first + page - 1).min(count - 1);
    let cursor = selection.filter(|n| (first..=last).contains(n));
    let mut scroll = None;
    let select = match key {
        Key::Number(n) if n > 0 && n <= last - first + 1 => first + n - 1,
        Key::Number(_) => return Movement::default(),
        Key::Home => 0,
        Key::End => count - 1,
        Key::Up => cursor.map_or(last, |n| n.saturating_sub(1)),
        Key::Down => cursor.map_or(first, |n| (n + 1).min(count - 1)),
        Key::PageDown => {
            scroll = Some((first + page).min(count.saturating_sub(page)));
            (cursor.unwrap_or(first) + page).min(count - 1)
        }
        Key::PageUp => {
            scroll = Some(first.saturating_sub(page));
            cursor.unwrap_or(first).saturating_sub(page)
        }
    };
    Movement {
        select: Some(select),
        scroll,
    }
}

#[repr(C)]
#[derive(Debug, Copy, Clone)]
pub struct Geometry {
    pub step: f64,
    pub gap: f64,
    pub width: f64,
    pub height: f64,
    pub horizontal: u8,
}

impl Geometry {
    pub fn new(count: usize, width: f64, height: f64, gap: f64, horizontal: bool) -> Self {
        let columns = count.clamp(1, METRICS.visible) as f64;
        let step = if horizontal {
            (width + gap) / columns
        } else {
            height + gap
        };
        Self {
            step,
            gap,
            width,
            height,
            horizontal: horizontal as u8,
        }
    }

    pub fn row(&self, index: usize) -> crate::placement::Rect {
        let start = (index as f64 * self.step).floor();
        if self.horizontal != 0 {
            crate::placement::Rect {
                x: start,
                y: 0.,
                width: ((index as f64 + 1.) * self.step).floor() - start - self.gap,
                height: self.height,
            }
        } else {
            crate::placement::Rect {
                x: 0.,
                y: start,
                width: self.width,
                height: self.height,
            }
        }
    }

    /// Inverse of rounded card starts. The gaps are not clickable.
    pub fn hit(&self, count: usize, point: f64) -> Option<usize> {
        if !point.is_finite() || point < 0. || self.step <= 0. {
            return None;
        }
        // The division can round to the opposite side of a whole-point
        // boundary from row(). Compare the actual frame of each possible hit.
        let estimate = (point / self.step) as usize;
        let last = count.checked_sub(1)?.min(estimate.saturating_add(1));
        (estimate.saturating_sub(1)..=last).find(|&i| {
            let frame = self.row(i);
            let (start, extent) = if self.horizontal != 0 {
                (frame.x, frame.width)
            } else {
                (frame.y, frame.height)
            };
            point >= start && point < start + extent
        })
    }

    pub fn viewport(&self, count: usize, offset: f64, extent: f64, accessible: bool) -> Viewport {
        if count == 0 || extent <= 0. || self.step <= 0. {
            return Viewport::default();
        }
        let first = ((offset / self.step) as usize).min(count - 1);
        let last = (((offset + extent - 1.) / self.step) as usize).clamp(first, count - 1);
        Viewport {
            first,
            last,
            begin: if accessible {
                0
            } else {
                first.saturating_sub(1)
            },
            end: if accessible {
                count
            } else {
                last.saturating_add(2).min(count)
            },
        }
    }
}

#[repr(C)]
#[derive(Debug, Copy, Clone, Default, PartialEq, Eq)]
pub struct Viewport {
    pub first: usize,
    pub last: usize,
    pub begin: usize,
    pub end: usize,
}

/// Match the path under a stationary pointer even if a save replaced its
/// contents. Selection and file operations separately require an exact identity.
pub fn hover_target(index: usize, count: usize, anchor: Option<(usize, usize)>) -> Option<usize> {
    let last = count.checked_sub(1)?;
    let target = match anchor {
        Some((before, after)) if after >= before => index.saturating_add(after - before),
        Some((before, after)) => index.saturating_sub(before - after),
        None => index,
    };
    Some(target.min(last))
}

/// Shortcut restrictions use semantic modifiers, independent of platform bits.
pub const COMMAND: u8 = 1;
pub const OPTION: u8 = 2;
pub const SHIFT: u8 = 4;
pub const CONTROL: u8 = 8;

#[derive(Debug, Copy, Clone, PartialEq, Eq)]
pub enum Chord {
    StandardEdit,
    Reserved,
    Available,
}

pub fn shortcut(key: u8, modifiers: u8, global: Option<u8>) -> Chord {
    let key = key.to_ascii_lowercase();
    match (modifiers, key) {
        (COMMAND, b'c' | b'v') => Chord::StandardEdit,
        (COMMAND, b'q' | b'w' | b'r' | b'o' | b' ') | (0, b'0'..=b'9') => Chord::Reserved,
        (m, k) if m == OPTION | SHIFT && Some(k) == global.map(|c| c.to_ascii_lowercase()) => {
            Chord::Reserved
        }
        _ => Chord::Available,
    }
}

/// A label uses the shortest unambiguous suffix. Components are host-interned
/// equality classes, so local normalization rules never leak paths to the core.
/// The host submits distinct folders, not one entry per file.
pub fn suffix_lengths(folders: &[&[u32]]) -> Vec<usize> {
    use std::collections::HashMap;
    let mut edges = HashMap::new();
    let mut counts = vec![0usize];
    for parts in folders {
        let mut node = 0;
        for &name in parts.iter().rev() {
            node = *edges.entry((node, name)).or_insert_with(|| {
                let next = counts.len();
                counts.push(0);
                next
            });
            counts[node] += 1;
        }
    }
    folders
        .iter()
        .map(|parts| {
            let mut node = 0;
            for (index, &name) in parts.iter().rev().enumerate() {
                node = edges[&(node, name)];
                if counts[node] == 1 {
                    return index + 1;
                }
            }
            0
        })
        .collect()
}
