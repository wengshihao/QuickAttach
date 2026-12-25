//! A single AppKit drag source for manual and attached suggestions. A
//! press owns one row, even while a newer index is published or a menu
//! opens. Crossing the threshold consumes the press before validation.
use super::*;
use crate::darwin::{appearance::Face, drag, scan::DiskStamp, tree::Folder};
use block2::{DynBlock, RcBlock};
use objc2::{runtime::ProtocolObject, DefinedClass, Message};
use objc2_foundation::NSURL;
use quick_core::placement::Rect;
use std::{
    cell::{Cell, RefCell},
    sync::Arc,
};

type Callback = dyn Fn(*const NSButton, u8) -> u8;
type Menu = dyn Fn() -> *mut NSMenu;

#[repr(u8)]
enum Input {
    Start,
    Released,
    Preview,
    Reveal,
    Copied,
    Cancelled,
}

struct Row {
    face: Face,
    original: Retained<AnyObject>,
    url: Retained<NSURL>,
    folder: Arc<Folder>,
    stamp: DiskStamp,
    attached: bool,
    notify: RcBlock<Callback>,
    menu: Option<RcBlock<Menu>>,
    feedback: Cell<u8>,
    tracking_menu: Cell<bool>,
    hovered: Cell<bool>,
    down: RefCell<Option<Retained<NSEvent>>>,
}

define_class!(
    #[unsafe(super=NSButton)]
    #[thread_kind=MainThreadOnly]
    #[ivars=Row]
    struct QuickAttachFileRow;
    unsafe impl NSObjectProtocol for QuickAttachFileRow {}
    unsafe impl NSMenuDelegate for QuickAttachFileRow {
        #[unsafe(method(menuWillOpen:))]
        fn opening(&self, _menu: &NSMenu) {
            self.menu_state(true);
        }
        #[unsafe(method(menuDidClose:))]
        fn closing(&self, _menu: &NSMenu) {
            self.menu_state(false);
        }
    }
    impl QuickAttachFileRow {
        #[unsafe(method(isFlipped))]
        fn flipped(&self) -> bool {
            true
        }
        #[unsafe(method(acceptsFirstMouse:))]
        fn first(&self, _event: Option<&NSEvent>) -> bool {
            true
        }
        #[unsafe(method(mouseDownCanMoveWindow))]
        fn movable(&self) -> bool {
            false
        }
        #[unsafe(method(resetCursorRects))]
        fn cursors(&self) {
            unsafe {
                let _: () = msg_send![super(self), resetCursorRects];
            }
            if self.isEnabled() {
                self.addCursorRect_cursor(self.visibleRect(), &NSCursor::openHandCursor());
            }
        }
        #[unsafe(method(drawRect:))]
        fn draw(&self, _dirty: NSRect) {
            let state = self.ivars();
            let size = self.bounds().size;
            let hover = self.isEnabled() && (state.hovered.get() || state.tracking_menu.get());
            let frame = Rect {
                x: 0.,
                y: 0.,
                width: size.width,
                height: size.height,
            };
            state
                .face
                .draw(frame, state.feedback.get(), hover, self.isHighlighted());
        }
        #[unsafe(method(mouseDown:))]
        fn press(&self, event: &NSEvent) {
            if !self.isEnabled() {
                return;
            }
            if event
                .modifierFlags()
                .contains(NSEventModifierFlags::Control)
            {
                self.context_menu(event);
                return;
            }
            self.ivars().down.replace(Some(event.retain()));
            if self.ivars().attached {
                self.highlight(true);
            }
        }
        #[unsafe(method(mouseUp:))]
        fn release(&self, event: &NSEvent) {
            let _held = self.retain();
            if self.ivars().down.take().is_none() {
                return;
            }
            if self.ivars().attached {
                self.highlight(false);
            }
            let point = self.convertPoint_fromView(event.locationInWindow(), None);
            let r = self.visibleRect();
            if self.isEnabled()
                && point.x >= r.origin.x
                && point.x < r.origin.x + r.size.width
                && point.y >= r.origin.y
                && point.y < r.origin.y + r.size.height
            {
                self.activate();
                if !self.ivars().attached && event.clickCount() == 2 {
                    self.notify(Input::Preview);
                }
            }
            self.notify(Input::Released);
        }
        #[unsafe(method(mouseDragged:))]
        fn drag_file(&self, event: &NSEvent) {
            let row = self.ivars();
            let start = {
                let mut press = row.down.borrow_mut();
                let Some(down) = press.as_ref() else { return };
                let a = down.locationInWindow();
                let b = event.locationInWindow();
                if (a.x - b.x).hypot(a.y - b.y) <= 4. {
                    return;
                }
                press.take().unwrap()
            };
            let retained = self.retain();
            if row.attached {
                self.highlight(false);
            }
            if !self.isEnabled() || !self.notify(Input::Start) {
                self.notify(Input::Released);
                return;
            }
            let ended = RcBlock::new(move |op: usize| {
                let event = if NSDragOperation(op).contains(NSDragOperation::Copy) {
                    Input::Copied
                } else {
                    Input::Cancelled
                };
                retained.notify(event);
            });
            if !drag::begin(
                self,
                &start,
                &row.url,
                row.stamp,
                &row.folder,
                &row.face.icon,
                ended,
            ) {
                self.notify(Input::Cancelled);
            }
        }
        #[unsafe(method(accessibilityPerformPress))]
        fn accessible_press(&self) -> bool {
            self.isEnabled() && self.activate()
        }
        #[unsafe(method(rightMouseDown:))]
        fn right(&self, event: &NSEvent) {
            self.context_menu(event);
        }
        #[unsafe(method_id(menuForEvent:))]
        fn menu(&self, _event: &NSEvent) -> Option<Retained<NSMenu>> {
            self.inspections()
        }
        #[unsafe(method(preview:))]
        fn preview(&self, _sender: &NSMenuItem) {
            self.notify(Input::Preview);
        }
        #[unsafe(method(reveal:))]
        fn reveal(&self, _sender: &NSMenuItem) {
            self.notify(Input::Reveal);
        }
    }
);
impl QuickAttachFileRow {
    fn activate(&self) -> bool {
        let target = self.target();
        unsafe { self.sendAction_to(self.action(), target.as_deref()) }
    }
    fn notify(&self, event: Input) -> bool {
        let button: &NSButton = self;
        self.ivars().notify.call((button, event as u8)) != 0
    }
    fn menu_state(&self, open: bool) {
        self.ivars().tracking_menu.set(open);
        NSView::setNeedsDisplay(self, true);
    }
    fn inspections(&self) -> Option<Retained<NSMenu>> {
        if !self.isEnabled() {
            return None;
        }
        if let Some(make) = &self.ivars().menu {
            return unsafe { Retained::retain(make.call(())) };
        }
        let menu = NSMenu::new(self.mtm());
        menu.setDelegate(Some(ProtocolObject::from_ref(self)));
        for (label, icon, action) in [
            ("Preview", "eye", sel!(preview:)),
            ("Show in Finder", "folder", sel!(reveal:)),
        ] {
            let entry = unsafe {
                menu.addItemWithTitle_action_keyEquivalent(&local(label), Some(action), &text(""))
            };
            unsafe {
                entry.setTarget(Some(self));
            }
            entry.setImage(symbol(icon).as_deref());
        }
        Some(menu)
    }
    fn context_menu(&self, event: &NSEvent) {
        let _held = self.retain();
        if let Some(menu) = self.inspections() {
            NSMenu::popUpContextMenu_withEvent_forView(&menu, event, self);
        }
    }
    fn feedback(&self, value: u8) {
        if self.ivars().feedback.replace(value) == value {
            return;
        }
        let selected = matches!(value, 1 | 3);
        unsafe {
            let _: () = msg_send![self,setAccessibilitySelected:selected];
        }
        NSView::setNeedsDisplay(self, true);
    }
}

#[repr(C)]
pub struct Model {
    stamp: DiskStamp,
    index: isize,
    attached: bool,
    image: bool,
    selected: bool,
}

/// # Safety
/// The caller provides a retained folder, bound metadata for one row and
/// main-thread AppKit callbacks. Only this constructor makes file buttons.
#[no_mangle]
pub(in crate::darwin) unsafe extern "C" fn qa_file_button(
    model: Model,
    original: &AnyObject,
    url: &NSURL,
    folder: *const Folder,
    source: &NSString,
    age: &NSString,
    compact: &NSString,
    size: &NSString,
    target: &AnyObject,
    action: Sel,
    notify: &DynBlock<Callback>,
    menu: Option<&DynBlock<Menu>>,
) -> *mut NSButton {
    let Some(mtm) = MainThreadMarker::new() else {
        return std::ptr::null_mut();
    };
    let name = url.lastPathComponent().unwrap_or_else(|| text(""));
    let ext = url
        .pathExtension()
        .map(|v| v.to_string())
        .unwrap_or_default();
    let face = Face::new(
        name.clone(),
        source.retain(),
        compact.retain(),
        size.retain(),
        &ext,
        model.image,
    );
    Arc::increment_strong_count(folder);
    let state = Row {
        face,
        original: original.retain(),
        url: url.retain(),
        folder: Arc::from_raw(folder),
        stamp: model.stamp,
        attached: model.attached,
        notify: notify.copy(),
        menu: menu.map(|block| block.copy()),
        feedback: Cell::new(255),
        tracking_menu: Cell::new(false),
        hovered: Cell::new(false),
        down: RefCell::default(),
    };
    let allocated = QuickAttachFileRow::alloc(mtm).set_ivars(state);
    let row: Retained<QuickAttachFileRow> = msg_send![super(allocated),initWithFrame:NSRect::ZERO];
    row.setBordered(false);
    row.setButtonType(NSButtonType::MomentaryChange);
    row.setTitle(&text(""));
    row.setTag(model.index);
    row.setTarget(Some(target));
    row.setAction(Some(action));
    let help = if model.attached {
        format!(
            "{}\n{}",
            local("Click to select or drag to copy."),
            local("Right-click a file to preview it or show it in Finder.")
        )
    } else {
        local("Click to select, drag to copy, double-click to preview").to_string()
    };
    let detail = format!("{source} · {age}");
    let template = local(if model.attached {
        "Select %@, %@, %@"
    } else {
        "%@, %@, %@"
    });
    let mut args = [name.to_string(), detail.clone(), size.to_string()].into_iter();
    let mut caption = String::new();
    for (i, piece) in template.to_string().split("%@").enumerate() {
        if i > 0 {
            caption.push_str(&args.next().unwrap_or_default());
        }
        caption.push_str(piece);
    }
    let _: () = msg_send![&*row,setAccessibilityElement:true];
    label(&row, &text(&caption));
    let _: () = msg_send![&*row,setAccessibilityHelp:&*text(&help)];
    row.feedback(u8::from(model.selected));
    let path = url.path().unwrap_or_else(|| text(""));
    row.setToolTip(Some(&text(&format!("{path}\n{detail} · {size}\n{help}"))));
    Retained::into_raw(row).cast()
}

#[no_mangle]
pub extern "C" fn qa_row_feedback(button: &NSButton, value: u8) {
    if let Some(row) = button.downcast_ref::<QuickAttachFileRow>() {
        row.feedback(value);
    }
}
pub(super) fn qa_row_hover(view: &NSView, value: bool) {
    if let Some(row) = view.downcast_ref::<QuickAttachFileRow>() {
        if row.ivars().hovered.replace(value) != value {
            NSView::setNeedsDisplay(row, true);
        }
    }
}
#[no_mangle]
pub extern "C" fn qa_row_state(view: &NSView) -> u8 {
    let Some(row) = view.downcast_ref::<QuickAttachFileRow>() else {
        return 0;
    };
    let state = row.ivars();
    state.feedback.get()
        | (u8::from(state.down.borrow().is_some()) << 2)
        | (u8::from(state.tracking_menu.get()) << 3)
        | (u8::from(state.hovered.get()) << 4)
}
#[no_mangle]
pub extern "C" fn qa_row_file(view: &NSView) -> *const AnyObject {
    view.downcast_ref::<QuickAttachFileRow>()
        .map_or(std::ptr::null(), |r| Retained::as_ptr(&r.ivars().original))
}
