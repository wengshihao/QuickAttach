//! One document implementation for the non-activating accessory and palette.
//! The slot vector is indexed in recommendation order. Views are materialized
//! near the viewport and can move without changing their bound file.
use super::rows::{qa_row_feedback, qa_row_hover, qa_row_state};
use super::*;
use crate::darwin::scrollbar::install_scrollbar;
use block2::{DynBlock, RcBlock};
use objc2::{AnyThread, DefinedClass, Message};
use objc2_foundation::{NSNotification, NSNotificationCenter};
use quick_core::list::{hover_target, Geometry};
use std::cell::{Cell, OnceCell, RefCell};

type Button = Retained<NSButton>;
type Build = dyn Fn(isize) -> *mut NSButton;
type Reuse = dyn Fn(usize) -> isize;
type Records = NSArray<AnyObject>;

define_class!(
    #[unsafe(super=NSView)]
    #[thread_kind=MainThreadOnly]
    struct QuickAttachDocument;
    unsafe impl NSObjectProtocol for QuickAttachDocument {}
    impl QuickAttachDocument {
        #[unsafe(method(isFlipped))]
        fn flipped(&self) -> bool {
            true
        }
    }
);

struct List {
    doc: Retained<QuickAttachDocument>,
    counter: Retained<NSTextField>,
    area: OnceCell<Retained<NSTrackingArea>>,
    slots: RefCell<Vec<Option<Button>>>,
    geometry: Cell<Geometry>,
    count: Cell<usize>,
    arranging: Cell<bool>,
    show: Cell<bool>,
    hovered: Cell<Option<usize>>,
    builder: RefCell<Option<RcBlock<Build>>>,
    changed: RefCell<Option<RcBlock<dyn Fn()>>>,
    last_range: Cell<Option<(usize, usize, usize)>>,
    #[cfg(feature = "offscreen")]
    pointer: Cell<Option<NSPoint>>,
}

fn voice_over() -> bool {
    unsafe { msg_send![&*NSWorkspace::sharedWorkspace(), isVoiceOverEnabled] }
}
fn inside(r: NSRect, p: NSPoint) -> bool {
    p.x >= r.origin.x
        && p.y >= r.origin.y
        && p.x < r.origin.x + r.size.width
        && p.y < r.origin.y + r.size.height
}
fn contains(outer: NSRect, r: NSRect) -> bool {
    r.origin.x >= outer.origin.x
        && r.origin.y >= outer.origin.y
        && r.origin.x + r.size.width <= outer.origin.x + outer.size.width
        && r.origin.y + r.size.height <= outer.origin.y + outer.size.height
}
impl List {
    fn new(mtm: MainThreadMarker) -> Self {
        let counter = NSTextField::labelWithString(&text(""), mtm);
        counter.setAlignment(NSTextAlignment::Center);
        counter.setTextColor(Some(&NSColor::secondaryLabelColor()));
        counter.setFont(Some(&NSFont::monospacedDigitSystemFontOfSize_weight(
            10.5,
            unsafe { NSFontWeightMedium },
        )));
        let doc = unsafe { msg_send![QuickAttachDocument::alloc(mtm),initWithFrame:NSRect::ZERO] };
        Self {
            doc,
            counter,
            area: OnceCell::new(),
            slots: RefCell::default(),
            geometry: Cell::new(Geometry::new(0, 0., 1., 0., false)),
            count: Cell::new(0),
            arranging: Cell::new(true),
            show: Cell::new(true),
            hovered: Cell::default(),
            builder: RefCell::default(),
            changed: RefCell::default(),
            last_range: Cell::default(),
            #[cfg(feature = "offscreen")]
            pointer: Cell::default(),
        }
    }
    fn frame(&self, i: usize) -> NSRect {
        let r = self.geometry.get().row(i);
        rect(r.x, r.y, r.width, r.height)
    }
    fn horizontal(&self) -> bool {
        self.geometry.get().horizontal != 0
    }
    fn get(&self, i: usize) -> Option<Button> {
        self.slots.borrow().get(i)?.clone()
    }
    fn buttons(&self) -> Vec<Button> {
        self.slots.borrow().iter().flatten().cloned().collect()
    }
    fn track(&self, index: Option<usize>) {
        let old = self.hovered.replace(index);
        if old == index {
            return;
        }
        if let Some(row) = old.and_then(|i| self.get(i)) {
            qa_row_hover(&row, false);
        }
        if let Some(row) = index.and_then(|i| self.get(i)) {
            qa_row_hover(&row, true);
        }
    }
}

define_class!(
    #[unsafe(super=NSScrollView)]
    #[thread_kind=MainThreadOnly]
    #[ivars=List]
    struct QuickAttachList;
    unsafe impl NSObjectProtocol for QuickAttachList {}
    impl QuickAttachList {
        #[unsafe(method_id(buttonAt:))]
        fn button(&self, index: isize) -> Option<Button> {
            self.ivars().get(index as usize)
        }
        #[unsafe(method_id(buttons))]
        fn buttons(&self) -> Retained<NSArray<NSButton>> {
            NSArray::from_retained_slice(&self.ivars().buttons())
        }
        #[unsafe(method_id(counter))]
        fn counter(&self) -> Retained<NSTextField> {
            self.ivars().counter.clone()
        }
        #[unsafe(method(pressed))]
        fn pressed(&self) -> bool {
            self.ivars()
                .slots
                .borrow()
                .iter()
                .flatten()
                .any(|b| qa_row_state(b) & 4 != 0)
        }
        #[unsafe(method(interacting))]
        fn interacting(&self) -> bool {
            let accessible = voice_over();
            self.ivars().buttons().iter().any(|b| {
                qa_row_state(b) & 12 != 0
                    || b.isHighlighted()
                    || accessible && unsafe { msg_send![&**b, isAccessibilityFocused] }
            })
        }
        #[unsafe(method(setOnScroll:))]
        fn listen(&self, listener: &DynBlock<dyn Fn()>) {
            self.ivars().changed.replace(Some(listener.copy()));
        }
        #[unsafe(method(showsRange))]
        fn shows_range(&self) -> bool {
            self.ivars().show.get()
        }
        #[unsafe(method(setShowsRange:))]
        fn objc_range(&self, show: bool) {
            self.range(show)
        }
        #[unsafe(method(rowWidth))]
        fn width(&self) -> f64 {
            self.ivars().geometry.get().row(0).width
        }
        #[unsafe(method(position))]
        fn objc_position(&self) -> f64 {
            self.position()
        }
        #[unsafe(method(start))]
        fn objc_start(&self) -> bool {
            self.start()
        }
        #[unsafe(method(end))]
        fn end(&self) -> bool {
            self.offset() + self.extent() >= self.length() - 0.5
        }
        #[unsafe(method(scrollable))]
        fn objc_scrollable(&self) -> bool {
            self.scrollable()
        }
        #[unsafe(method(scrolled:))]
        fn scrolled(&self, _note: &NSNotification) {
            self.update();
        }
        #[unsafe(method(updateTrackingAreas))]
        fn areas(&self) {
            unsafe {
                let _: () = msg_send![super(self), updateTrackingAreas];
            }
            let list = self.ivars();
            if list.area.get().is_none() {
                let flags = NSTrackingAreaOptions::InVisibleRect
                    | NSTrackingAreaOptions::ActiveAlways
                    | NSTrackingAreaOptions::MouseEnteredAndExited
                    | NSTrackingAreaOptions::MouseMoved;
                let area = unsafe {
                    NSTrackingArea::initWithRect_options_owner_userInfo(
                        NSTrackingArea::alloc(),
                        NSRect::ZERO,
                        flags,
                        Some(self),
                        None,
                    )
                };
                let _ = list.area.set(area.clone());
                self.addTrackingArea(&area);
            }
            if !list.arranging.get() {
                list.track(self.hit());
            }
        }
        #[unsafe(method(mouseEntered:))]
        fn enter(&self, e: &NSEvent) {
            if self.own_area(e) {
                self.ivars().track(self.hit());
            } else {
                unsafe {
                    let _: () = msg_send![super(self),mouseEntered:e];
                }
            }
        }
        #[unsafe(method(mouseExited:))]
        fn leave(&self, e: &NSEvent) {
            if self.own_area(e) {
                self.ivars().track(None);
            } else {
                unsafe {
                    let _: () = msg_send![super(self),mouseExited:e];
                }
            }
        }
        #[unsafe(method(mouseMoved:))]
        fn moved(&self, e: &NSEvent) {
            self.ivars().track(self.hit());
            unsafe {
                let _: () = msg_send![super(self),mouseMoved:e];
            }
        }
        #[unsafe(method(scrollWheel:))]
        fn wheel(&self, e: &NSEvent) {
            if !self.scrollable() {
                return;
            }
            let horizontal = self.ivars().horizontal();
            if !horizontal && e.hasPreciseScrollingDeltas() {
                unsafe {
                    let _: () = msg_send![super(self),scrollWheel:e];
                }
                return;
            }
            let (x, y) = (e.scrollingDeltaX(), e.scrollingDeltaY());
            let delta = if horizontal && x.abs() > y.abs() {
                x
            } else {
                y
            };
            if delta != 0. {
                let units = if e.hasPreciseScrollingDeltas() {
                    self.ivars().geometry.get().step
                } else {
                    1.
                };
                self.move_to(self.position() - delta / units);
            }
        }
        #[unsafe(method(arrange:count:horizontal:attached:))]
        fn arrange(&self, frame: NSRect, count: usize, horizontal: bool, attached: bool) {
            let pos = self.position();
            let list = self.ivars();
            list.arranging.set(true);
            list.count.set(count);
            self.setFrame(frame);
            let (height, gap) = if attached { (50., 6.) } else { (60., 4.) };
            let length = (count as f64 * (height + gap) - gap).max(0.);
            if !horizontal && length > frame.size.height {
                install_scrollbar(self);
            } else {
                self.setHasVerticalScroller(false);
            }
            let width = self.contentSize().width;
            let geometry = Geometry::new(count, width, height, gap, horizontal);
            list.geometry.set(geometry);
            let bounds = if horizontal {
                rect(
                    0.,
                    0.,
                    (count as f64 * geometry.step - gap).ceil().max(0.),
                    height,
                )
            } else {
                rect(0., 0., width, length)
            };
            list.doc.setFrame(bounds);
            for row in list.buttons() {
                row.setFrame(list.frame(row.tag() as usize));
            }
            let removed = {
                let mut slots = list.slots.borrow_mut();
                if slots.len() > count {
                    slots.split_off(count)
                } else {
                    slots.resize_with(count, || None);
                    vec![]
                }
            };
            for row in removed.into_iter().flatten() {
                row.removeFromSuperview();
            }
            list.arranging.set(false);
            self.move_to(pos);
        }
        #[unsafe(method(bind:reuse:selected:build:))]
        fn bind(
            &self,
            pos: f64,
            reuse: Option<&DynBlock<Reuse>>,
            selected: isize,
            build: &DynBlock<Build>,
        ) {
            let list = self.ivars();
            list.arranging.set(true);
            list.track(None);
            list.builder.replace(Some(build.copy()));
            let mut kept = vec![None; list.count.get()];
            let prior = list.slots.take();
            for (i, row) in prior.into_iter().enumerate() {
                let Some(row) = row else { continue };
                let dest = reuse.and_then(|block| usize::try_from(block.call((i,))).ok());
                if let Some(j) = dest.filter(|&j| j < kept.len() && kept[j].is_none()) {
                    if i != j {
                        row.setTag(j as isize);
                        row.setFrame(list.frame(j));
                    }
                    qa_row_feedback(&row, u8::from(j as isize == selected));
                    kept[j] = Some(row);
                } else {
                    row.removeFromSuperview();
                }
            }
            list.slots.replace(kept);
            list.arranging.set(false);
            self.move_to(pos);
        }
        #[unsafe(method(move:))]
        fn objc_move_to(&self, pos: f64) {
            self.move_to(pos)
        }
        #[unsafe(method(reveal:))]
        fn reveal(&self, i: usize) {
            let list = self.ivars();
            if i >= list.count.get() {
                return;
            }
            let frame = list.frame(i);
            if !contains(list.doc.visibleRect(), frame) {
                list.doc.scrollRectToVisible(frame);
                self.update();
            }
        }
        #[unsafe(method(restore:to:))]
        fn objc_restore(&self, old: Option<&Records>, new: &Records) -> f64 {
            self.restore(old, new)
        }
        #[unsafe(method_id(follow:incoming:))]
        fn follow(&self, old: Option<&Records>, new: &Records) -> Retained<Records> {
            old.and_then(|prior| self.keep_target(prior, new))
                .unwrap_or_else(|| new.retain())
        }
        #[cfg(feature = "offscreen")]
        #[unsafe(method(setTestPointer:))]
        fn test_pointer(&self, value: Option<&objc2_foundation::NSValue>) {
            self.ivars()
                .pointer
                .set(value.map(|v| unsafe { msg_send![v, pointValue] }));
        }
    }
);

fn record_key(record: &AnyObject) -> Text {
    unsafe { msg_send![record, key] }
}
impl QuickAttachList {
    fn move_to(&self, pos: f64) {
        let value = (pos * self.ivars().geometry.get().step)
            .clamp(0., (self.length() - self.extent()).max(0.));
        let point = if self.ivars().horizontal() {
            NSPoint::new(value, 0.)
        } else {
            NSPoint::new(0., value)
        };
        let clip = self.contentView();
        clip.scrollToPoint(point);
        self.reflectScrolledClipView(&clip);
        self.update();
    }
    fn position(&self) -> f64 {
        (self.offset() / self.ivars().geometry.get().step).max(0.)
    }
    fn restore(&self, old: Option<&Records>, new: &Records) -> f64 {
        let Some(old) = old else { return 0. };
        let position = self.position();
        let index = position as usize;
        if self.start() || index >= old.count() {
            return 0.;
        }
        let key = record_key(&old.objectAtIndex(index));
        let Some(i) = new.iter().position(|r| record_key(&r) == key) else {
            return position;
        };
        i as f64 + position.fract()
    }
    fn start(&self) -> bool {
        self.offset() < 0.5
    }
    fn scrollable(&self) -> bool {
        self.length() > self.extent() + 0.5
    }
    fn range(&self, show: bool) {
        self.ivars().show.set(show);
        self.ivars().counter.setHidden(!show || !self.scrollable());
    }
    fn own_area(&self, e: &NSEvent) -> bool {
        e.trackingArea().is_some_and(|area| {
            self.ivars()
                .area
                .get()
                .is_some_and(|own| std::ptr::eq(&**own, &*area))
        })
    }
    fn length(&self) -> f64 {
        let size = self.ivars().doc.frame().size;
        if self.ivars().horizontal() {
            size.width
        } else {
            size.height
        }
    }
    fn extent(&self) -> f64 {
        let size = self.contentSize();
        if self.ivars().horizontal() {
            size.width
        } else {
            size.height
        }
    }
    fn offset(&self) -> f64 {
        let origin = self.contentView().bounds().origin;
        if self.ivars().horizontal() {
            origin.x
        } else {
            origin.y
        }
    }
    fn point(&self) -> Option<NSPoint> {
        #[cfg(feature = "offscreen")]
        if let Some(point) = self.ivars().pointer.get() {
            return Some(point);
        }
        let window = self.window()?;
        window
            .isVisible()
            .then(|| self.convertPoint_fromView(window.mouseLocationOutsideOfEventStream(), None))
    }
    fn hit(&self) -> Option<usize> {
        let point = self.point()?;
        if !inside(self.visibleRect(), point) {
            return None;
        }
        let list = self.ivars();
        let point = list.doc.convertPoint_fromView(point, Some(self));
        if !inside(list.doc.visibleRect(), point) {
            return None;
        }
        let axis = if list.horizontal() { point.x } else { point.y };
        let i = list.geometry.get().hit(list.count.get(), axis)?;
        inside(list.get(i)?.frame(), point).then_some(i)
    }
    fn keep_target(&self, old: &Records, new: &Records) -> Option<Retained<Records>> {
        let i = self.hit()?;
        if i >= old.count() || new.count() == 0 {
            return None;
        }
        let prior = old.objectAtIndex(i);
        let next = new
            .iter()
            .position(|record| unsafe { msg_send![&*record,sameLocation:&*prior] })?;
        let anchor = (!self.start()).then(|| {
            (
                self.position() as usize,
                self.restore(Some(old), new) as usize,
            )
        });
        let target = hover_target(i, new.count(), anchor)?;
        if next == target {
            return None;
        }
        let mut rows = new.to_vec();
        let hovered = rows.remove(next);
        rows.insert(target, hovered);
        Some(NSArray::from_retained_slice(&rows))
    }
    fn update(&self) {
        let state = self.ivars();
        let count = state.count.get();
        if state.arranging.get() || count == 0 {
            return;
        }
        let view = state
            .geometry
            .get()
            .viewport(count, self.offset(), self.extent(), voice_over());
        self.range(state.show.get());
        let range = (view.first + 1, view.last + 1, count);
        if state.last_range.replace(Some(range)) != Some(range) {
            let (first, last, total) = range;
            let value = if first == last {
                format!("{first} / {total}")
            } else {
                format!("{first}–{last} / {total}")
            };
            state.counter.setStringValue(&text(&value));
        }
        let changed = state.changed.borrow().clone();
        if let Some(changed) = changed {
            changed.call(());
        }
        let build = state.builder.borrow().clone();
        let Some(build) = build else { return };
        for i in view.begin..view.end {
            if state.slots.borrow().get(i).is_none_or(Option::is_some) {
                continue;
            }
            let Some(row) = (unsafe { Retained::retain(build.call((i as isize,))) }) else {
                continue;
            };
            row.setFrame(state.frame(i));
            state.slots.borrow_mut()[i] = Some(row.clone());
            state.doc.addSubview(&row);
        }
        state.track(self.hit());
    }
}

#[no_mangle]
pub extern "C" fn qa_list_new() -> *mut NSScrollView {
    let Some(mtm) = MainThreadMarker::new() else {
        return std::ptr::null_mut();
    };
    let allocated = QuickAttachList::alloc(mtm).set_ivars(List::new(mtm));
    let list: Retained<QuickAttachList> =
        unsafe { msg_send![super(allocated),initWithFrame:NSRect::ZERO] };
    list.setDrawsBackground(false);
    list.setAutomaticallyAdjustsContentInsets(false);
    list.setHorizontalScrollElasticity(NSScrollElasticity::None);
    list.setVerticalScrollElasticity(NSScrollElasticity::None);
    list.setDocumentView(Some(&list.ivars().doc));
    let clip = list.contentView();
    clip.setPostsBoundsChangedNotifications(true);
    unsafe {
        NSNotificationCenter::defaultCenter().addObserver_selector_name_object(
            &list,
            sel!(scrolled:),
            Some(NSViewBoundsDidChangeNotification),
            Some(&clip),
        );
    }
    list.ivars().arranging.set(false);
    Retained::into_raw(list).cast()
}
