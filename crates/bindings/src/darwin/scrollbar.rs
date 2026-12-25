//! AppKit retains the entire native knob for tracking, keyboard navigation
//! and overlay fading. Only its drawing and pointer feedback are customized.
use objc2::{define_class, msg_send, rc::Retained, AnyThread, DefinedClass, MainThreadOnly};
use objc2_app_kit::{
    NSBezierPath, NSColor, NSEvent, NSScrollView, NSScroller, NSScrollerPart, NSScrollerStyle,
    NSTrackingArea, NSTrackingAreaOptions, NSWorkspace,
};
use objc2_foundation::{NSObjectProtocol, NSPoint, NSRect, NSSize};
use std::cell::Cell;

#[derive(Default)]
struct State {
    tracking: Cell<bool>,
    hovered: Cell<bool>,
    held: Cell<bool>,
}
define_class!(
    #[unsafe(super=NSScroller)]
    #[thread_kind=MainThreadOnly]
    #[ivars = State]
    struct QuickAttachScroller;

    unsafe impl NSObjectProtocol for QuickAttachScroller {}
    impl QuickAttachScroller {
        #[unsafe(method(isCompatibleWithOverlayScrollers))]
        fn overlay() -> bool {
            true
        }
        #[unsafe(method(isOpaque))]
        fn opaque(&self) -> bool {
            false
        }
        #[unsafe(method(updateTrackingAreas))]
        fn update(&self) {
            unsafe {
                let _: () = msg_send![super(self), updateTrackingAreas];
            }
            if self.ivars().tracking.replace(true) {
                return;
            }
            let area = unsafe {
                NSTrackingArea::initWithRect_options_owner_userInfo(
                    NSTrackingArea::alloc(),
                    NSRect::ZERO,
                    NSTrackingAreaOptions::InVisibleRect
                        | NSTrackingAreaOptions::ActiveAlways
                        | NSTrackingAreaOptions::MouseEnteredAndExited,
                    Some(self),
                    None,
                )
            };
            self.addTrackingArea(&area);
        }
        #[unsafe(method(mouseEntered:))]
        fn enter(&self, event: &NSEvent) {
            unsafe {
                let _: () = msg_send![super(self),mouseEntered:event];
            }
            self.ivars().hovered.set(true);
            objc2_app_kit::NSView::setNeedsDisplay(self, true);
        }
        #[unsafe(method(mouseExited:))]
        fn leave(&self, event: &NSEvent) {
            unsafe {
                let _: () = msg_send![super(self),mouseExited:event];
            }
            self.ivars().hovered.set(false);
            objc2_app_kit::NSView::setNeedsDisplay(self, true);
        }
        #[unsafe(method(trackKnob:))]
        fn track(&self, event: &NSEvent) {
            self.ivars().held.set(true);
            objc2_app_kit::NSView::setNeedsDisplay(self, true);
            unsafe {
                let _: () = msg_send![super(self),trackKnob:event];
            }
            self.ivars().held.set(false);
            objc2_app_kit::NSView::setNeedsDisplay(self, true);
        }
        #[unsafe(method(drawKnobSlotInRect:highlight:))]
        fn slot(&self, _rect: NSRect, _highlight: bool) {}
        #[unsafe(method(drawKnob))]
        fn draw(&self) {
            let knob = self.rectForPart(NSScrollerPart::Knob);
            let contrast = NSWorkspace::sharedWorkspace().accessibilityDisplayShouldIncreaseContrast();
            let style = self.scrollerStyle() == NSScrollerStyle::Overlay;
            let Some((frame, radius, opacity)) = ink(
                knob,
                style,
                contrast,
                self.ivars().held.get(),
                self.ivars().hovered.get(),
            ) else {
                return;
            };
            NSColor::labelColor()
                .colorWithAlphaComponent(opacity)
                .setFill();
            NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(frame, radius, radius).fill();
        }
    }
);
fn ink(
    knob: NSRect,
    overlay: bool,
    contrast: bool,
    held: bool,
    hover: bool,
) -> Option<(NSRect, f64, f64)> {
    let NSSize { width, height } = knob.size;
    if width <= 0. || height <= 0. {
        return None;
    }
    let (bar, opacity) = if contrast {
        (5., 0.72)
    } else if held {
        (5., 0.55)
    } else if hover {
        (5., 0.38)
    } else {
        (3., 0.23)
    };
    let x = knob.origin.x;
    let y = knob.origin.y;
    let start = if overlay {
        x + width - bar - 1.
    } else {
        (x + (width - bar) * 0.5).round()
    };
    let frame = NSRect::new(
        NSPoint::new(x.max(start), y + 1.),
        NSSize::new(width.min(bar), (height - 2.).max(1.)),
    );
    Some((frame, bar * 0.5, opacity))
}

#[no_mangle]
pub extern "C" fn qa_scroll_custom(scroll: &NSScrollView) -> bool {
    scroll.verticalScroller().is_some_and(|s| {
        s.isKindOfClass(<QuickAttachScroller as objc2::ClassType>::class())
            && unsafe {
                msg_send![
                    <QuickAttachScroller as objc2::ClassType>::class(),
                    isCompatibleWithOverlayScrollers
                ]
            }
    })
}
pub(super) fn install_scrollbar(scroll: &NSScrollView) {
    if !qa_scroll_custom(scroll) {
        let frame = NSRect::new(NSPoint::ZERO, NSSize::new(15., 100.));
        let custom = QuickAttachScroller::alloc(scroll.mtm()).set_ivars(State::default());
        let scroller: Retained<QuickAttachScroller> =
            unsafe { msg_send![super(custom),initWithFrame:frame] };
        scroll.setVerticalScroller(Some(&scroller));
    }
    scroll.setHasVerticalScroller(true);
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn overlay_ink_and_centered_legacy_ink_leave_hit_size_alone() {
        let rect = NSRect::new(NSPoint::new(0., 8.), NSSize::new(15., 42.));
        let (quiet, _, normal) = ink(rect, true, false, false, false).unwrap();
        assert_eq!(quiet.origin, NSPoint::new(11., 9.));
        assert_eq!(quiet.size, NSSize::new(3., 40.));
        let (active, _, pressed) = ink(rect, false, false, true, false).unwrap();
        assert_eq!(active.origin.x, 5.);
        assert_eq!(active.size.width, 5.);
        assert!(normal < pressed);
        assert!(ink(rect, true, true, false, false).unwrap().2 > pressed);
        assert!(ink(NSRect::ZERO, false, true, true, true).is_none());
    }
}
