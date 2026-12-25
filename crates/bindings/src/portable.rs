use quick_core::index::RECENT_LIMIT;

/// The caller supplies a readable, aligned array for the duration of this call.
/// Swift can pass a null base address for an empty buffer.
pub(crate) unsafe fn input<'a, T>(ptr: *const T, count: usize) -> Option<&'a [T]> {
    if count == 0 {
        return Some(&[]);
    }
    if ptr.is_null() || count > (isize::MAX as usize) / std::mem::size_of::<T>() {
        return None;
    }
    Some(std::slice::from_raw_parts(ptr, count))
}

#[no_mangle]
pub extern "C" fn qa_recent_limit() -> usize {
    RECENT_LIMIT
}

use quick_core::{page, pdf, Page};

/// # Safety
/// Two borrowed RGBA buffers, each length bytes, and one writable result.
/// The bridge never holds references beyond this synchronous call.
#[no_mangle]
pub unsafe extern "C" fn qa_pdf_difference(
    a: *const u8,
    b: *const u8,
    length: usize,
    width: usize,
    height: usize,
    out: *mut Page,
) -> i32 {
    if out.is_null() || length > 1024 * 1024 * 4 {
        return 0;
    }
    std::panic::catch_unwind(|| {
        let summary = pdf::difference(input(a, length)?, input(b, length)?, width, height)?;
        out.write(summary);
        Some(1)
    })
    .ok()
    .flatten()
    .unwrap_or(0)
}

/// # Safety
/// Pass count readable summaries. A zero page number represents no difference.
#[no_mangle]
pub unsafe extern "C" fn qa_pdf_best(pages: *const Page, count: usize) -> Page {
    let Some(pages) = input(pages, count) else {
        return Page::default();
    };
    Page {
        area: page(pages, false).unwrap_or_default() as u64,
        interior: page(pages, true).unwrap_or_default() as u64,
    }
}

use quick_core::placement::{place, Metrics, Rect, METRICS};

#[repr(C)]
pub struct Panel {
    frame: Rect,
    alternate: Rect,
    horizontal: u8,
    overlay: u8,
}

/// # Safety
/// The input array and writable frame live until this call returns.
#[no_mangle]
pub unsafe extern "C" fn qa_guide(
    sheet: Rect,
    screens: *const Rect,
    count: usize,
    out: &mut Rect,
) -> u8 {
    let Some(visible) = input(screens, count) else {
        return 0;
    };
    let Some((frame, arrow)) = quick_core::placement::access_guide(sheet, visible) else {
        return 0;
    };
    *out = frame;
    arrow as u8
}

#[no_mangle]
pub extern "C" fn qa_panel_metrics() -> Metrics {
    METRICS
}

/// # Safety
/// Supply valid arrays for both rectangle counts and one writable panel.
/// The output is initialized only on success.
#[no_mangle]
pub unsafe extern "C" fn qa_place(
    sheet: Rect,
    screens: *const Rect,
    count: usize,
    total: usize,
    buttons: *const Rect,
    button_count: usize,
    output: *mut Panel,
) -> i32 {
    if output.is_null() {
        return 0;
    }
    let (Some(visible), Some(controls)) = (input(screens, count), input(buttons, button_count))
    else {
        return 0;
    };
    let Some(placement) = place(sheet, visible, total, controls) else {
        return 0;
    };
    output.write(Panel {
        frame: placement.frame,
        alternate: placement.alternate.unwrap_or_default(),
        horizontal: placement.horizontal as u8,
        overlay: placement.alternate.is_some() as u8,
    });
    1
}

use quick_core::updates::{self, Offer, Preferences};

#[no_mangle]
pub extern "C" fn qa_update_delay(elapsed: f64, failures: u32) -> f64 {
    updates::next_check((elapsed >= 0.).then_some(elapsed), failures)
}
#[no_mangle]
pub extern "C" fn qa_update_reminder() -> f64 {
    updates::REMINDER
}

#[repr(C)]
pub struct UpdateAdvice {
    badge: u8,
    immediate: u8,
    when_idle: u8,
}
#[no_mangle]
pub extern "C" fn qa_update_offer(
    build: i64,
    skipped: i64,
    deferred: i64,
    remaining: f64,
    automatic: u8,
    manual: u8,
) -> UpdateAdvice {
    let offer = Preferences {
        skipped,
        deferred,
        remaining,
        automatic: automatic != 0,
        manual: manual != 0,
    }
    .evaluate(build);
    UpdateAdvice {
        badge: (skipped != build) as u8,
        immediate: (offer == Offer::Immediate) as u8,
        when_idle: (offer == Offer::WhenIdle) as u8,
    }
}
