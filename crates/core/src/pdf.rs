//! Difference summaries for one pair of tightly packed RGBA pages. The host
//! controls rasterization and cancellation. No pixel data survives this call.
use crate::Page;

pub fn difference(left: &[u8], right: &[u8], width: usize, height: usize) -> Option<Page> {
    if width == 0 || height == 0 || width.max(height) > 1024 {
        return None;
    }
    let stride = width * 4;
    if left.len() != height * stride || left.len() != right.len() {
        return None;
    }
    let mut summary = Page::default();
    let margin = height * 15 / 100;
    for (y, (a, b)) in left
        .chunks_exact(stride)
        .zip(right.chunks_exact(stride))
        .enumerate()
    {
        if a == b {
            continue;
        }
        let count = a
            .as_chunks::<4>()
            .0
            .iter()
            .zip(b.as_chunks::<4>().0)
            .filter(|(x, y)| {
                (x[0].abs_diff(y[0]) > 12) | (x[1].abs_diff(y[1]) > 12) | (x[2].abs_diff(y[2]) > 12)
            })
            .count() as u64;
        summary.area += count;
        if (margin..height - margin).contains(&y) {
            summary.interior += count;
        }
    }
    Some(summary)
}

pub const MAX_BYTES: i64 = 25 * 1024 * 1024;
pub const MAX_PAGES: usize = 30;
const MAX_SECONDS: f64 = 12.;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(i32)]
pub enum Issue {
    Budget = 1,
    Encrypted,
    Invalid,
    Layout,
    DifferentCounts,
    Cancelled,
    Changed,
}

pub fn document(left: usize, right: usize, encrypted: bool) -> Result<usize, Issue> {
    if encrypted {
        Err(Issue::Encrypted)
    } else if left.max(right) > MAX_PAGES {
        Err(Issue::Budget)
    } else if left != right {
        Err(Issue::DifferentCounts)
    } else if left == 0 {
        Err(Issue::Invalid)
    } else {
        Ok(left)
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct BoxGeometry {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub rotation: i32,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RenderPlan {
    pub width: usize,
    pub height: usize,
    pub natural_width: f64,
    pub natural_height: f64,
}

impl RenderPlan {
    pub fn pair(a: BoxGeometry, b: BoxGeometry) -> Result<Self, Issue> {
        if a != b
            || a.width <= 0.
            || a.height <= 0.
            || ![a.x, a.y, a.width, a.height].iter().all(|x| x.is_finite())
        {
            return Err(Issue::Layout);
        }
        let (w, h) = if a.rotation % 180 == 0 {
            (a.width, a.height)
        } else {
            (a.height, a.width)
        };
        let scale = 1024. / w.max(h);
        let width = (w * scale).round().max(1.);
        let height = (h * scale).round().max(1.);
        if !scale.is_finite()
            || width > 1024.
            || height > 1024.
            || !(width / w).is_finite()
            || !(height / h).is_finite()
        {
            return Err(Issue::Layout);
        }
        Ok(Self {
            width: width as usize,
            height: height as usize,
            natural_width: w,
            natural_height: h,
        })
    }
}

/// A failed or cancelled comparison never publishes a partial winning page.
/// Per-page raster buffers are private to the native renderer.
pub fn compare(
    count: usize,
    mut cancelled: impl FnMut() -> bool,
    mut time: impl FnMut() -> f64,
    mut difference: impl FnMut(usize) -> Result<Page, Issue>,
) -> Result<Vec<Page>, Issue> {
    document(count, count, false)?;
    let started = time();
    let mut pages = Vec::with_capacity(count);
    for i in 1..=count {
        if cancelled() {
            return Err(Issue::Cancelled);
        }
        pages.push(difference(i)?);
        if time() - started > MAX_SECONDS || cancelled() {
            return Err(Issue::Cancelled);
        }
    }
    Ok(pages)
}

#[cfg(test)]
mod plan_tests {
    use super::*;

    #[test]
    fn rotated_layout_and_rejected_page_shapes() {
        let page = BoxGeometry {
            x: 0.,
            y: 0.,
            width: 612.,
            height: 792.,
            rotation: 90,
        };
        let plan = RenderPlan::pair(page, page).unwrap();
        assert_eq!((plan.width, plan.height), (1024, 791));
        assert_eq!(
            RenderPlan::pair(
                page,
                BoxGeometry {
                    rotation: 0,
                    ..page
                }
            ),
            Err(Issue::Layout)
        );
        for width in [0., -1., f64::NAN, f64::INFINITY, f64::from_bits(1)] {
            let bad = BoxGeometry { width, ..page };
            assert_eq!(RenderPlan::pair(bad, bad), Err(Issue::Layout));
        }
    }
    #[test]
    fn budgets_and_cancellation_apply_before_publishing() {
        assert_eq!(document(31, 31, false), Err(Issue::Budget));
        assert_eq!(document(3, 2, false), Err(Issue::DifferentCounts));
        assert_eq!(document(0, 0, true), Err(Issue::Encrypted));
        assert_eq!(document(0, 0, false), Err(Issue::Invalid));
        let mut clock = [0., 0.1, 12.01].into_iter();
        let mut visited = vec![];
        let result = compare(
            3,
            || false,
            || clock.next().unwrap(),
            |i| {
                visited.push(i);
                Ok(Page::default())
            },
        );
        assert_eq!(result, Err(Issue::Cancelled));
        assert_eq!(visited, [1, 2]);
    }
}
