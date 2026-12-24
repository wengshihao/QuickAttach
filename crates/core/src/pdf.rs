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
