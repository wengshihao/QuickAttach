//! Local drop destination and native open/save controls. The probe can only
//! cancel its own synthetic sheets, never press a confirmation button.
use super::receiver::{url, Receiver};
use block2::RcBlock;
use objc2::{
    define_class, msg_send, rc::Retained, runtime::ProtocolObject, sel, DefinedClass,
    MainThreadMarker, MainThreadOnly, Message,
};
use objc2_app_kit::*;
use objc2_foundation::{
    NSArray, NSNotification, NSObject, NSObjectProtocol, NSPoint, NSRect, NSSize, NSString, NSTimer,
};
use std::{
    cell::{Cell, RefCell},
    io::Write,
    rc::Rc,
};

const LABELS: [&str; 7] = [
    "打开",
    "Sheet",
    "仅 PDF",
    "多选",
    "目录",
    "保存",
    "普通提示",
];
const PLAN: [usize; 8] = [0, 1, 2, 3, 4, 5, 6, 0];

fn rect(x: f64, y: f64, width: f64, height: f64) -> NSRect {
    NSRect::new(NSPoint::new(x, y), NSSize::new(width, height))
}
fn flag(name: &str) -> bool {
    std::env::args().any(|arg| arg == name)
}
fn report(text: &str) {
    println!("{text}");
    let _ = std::io::stdout().flush();
}
struct State {
    status: Retained<NSTextField>,
    receiver: Receiver,
    pdf: bool,
}
impl State {
    fn signal(&self, text: &str) {
        self.status.setStringValue(&NSString::from_str(text));
        report(text);
    }
}
struct Target {
    state: Rc<State>,
    delivered: Cell<bool>,
}

define_class!(
    #[unsafe(super=NSView)]
    #[thread_kind=MainThreadOnly]
    #[ivars=Target]
    struct QuickAttachDropZone;
    unsafe impl NSObjectProtocol for QuickAttachDropZone {}
    impl QuickAttachDropZone {
        #[unsafe(method_id(hitTest:))]
        fn hit(&self, point: NSPoint) -> Option<Retained<NSView>> {
            let f = self.frame();
            (point.x >= f.origin.x
                && point.x < f.origin.x + f.size.width
                && point.y >= f.origin.y
                && point.y < f.origin.y + f.size.height)
                .then(|| Retained::into_super(self.retain()))
        }
        #[unsafe(method(drawRect:))]
        fn draw(&self, _area: NSRect) {
            NSColor::systemTealColor()
                .colorWithAlphaComponent(0.13)
                .setFill();
            NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(self.bounds(), 16., 16.).fill();
        }
    }
    unsafe impl NSDraggingDestination for QuickAttachDropZone {
        #[unsafe(method(draggingEntered:))]
        fn entered(&self, sender: &ProtocolObject<dyn NSDraggingInfo>) -> NSDragOperation {
            self.ivars().delivered.set(false);
            let mask = sender.draggingSourceOperationMask();
            self.ivars()
                .state
                .signal(&format!("已进入接收区 · mask {}", mask.0));
            mask & NSDragOperation::Copy
        }
        #[unsafe(method(draggingUpdated:))]
        fn updated(&self, sender: &ProtocolObject<dyn NSDraggingInfo>) -> NSDragOperation {
            sender.draggingSourceOperationMask() & NSDragOperation::Copy
        }
        #[unsafe(method(draggingExited:))]
        fn exited(&self, _sender: Option<&ProtocolObject<dyn NSDraggingInfo>>) {
            if !self.ivars().delivered.get() {
                self.ivars().state.signal("已离开接收区，未交付");
            }
        }
        #[unsafe(method(prepareForDragOperation:))]
        fn prepare(&self, sender: &ProtocolObject<dyn NSDraggingInfo>) -> bool {
            let ready = sender
                .draggingSourceOperationMask()
                .contains(NSDragOperation::Copy)
                && sender
                    .draggingPasteboard()
                    .availableTypeFromArray(&NSArray::from_slice(&[unsafe { NSPasteboardTypeFileURL }]))
                    .is_some();
            self.ivars().state.signal(if ready {
                "已准备复制"
            } else {
                "拒绝 · 仅接收文件复制"
            });
            ready
        }
        #[unsafe(method(performDragOperation:))]
        fn perform(&self, sender: &ProtocolObject<dyn NSDraggingInfo>) -> bool {
            let state = &self.ivars().state;
            let (message, ok) = state
                .receiver
                .accept(&sender.draggingPasteboard(), state.pdf, "拖放");
            state.signal(&message);
            self.ivars().delivered.set(ok);
            ok
        }
    }
);
struct Host {
    state: Rc<State>,
    window: Retained<NSWindow>,
    panel: RefCell<Option<Retained<NSSavePanel>>>,
}
define_class!(
    #[unsafe(super=NSObject)]
    #[thread_kind=MainThreadOnly]
    #[ivars=Host]
    struct QuickAttachFixtureDelegate;
    unsafe impl NSObjectProtocol for QuickAttachFixtureDelegate {}
    unsafe impl NSApplicationDelegate for QuickAttachFixtureDelegate {
        #[unsafe(method(applicationDidFinishLaunching:))]
        fn launched(&self, _note: &NSNotification) {
            self.setup()
        }
        #[unsafe(method(applicationShouldTerminateAfterLastWindowClosed:))]
        fn exit_on_close(&self, _sender: &NSApplication) -> bool {
            true
        }
    }
    impl QuickAttachFixtureDelegate {
        #[unsafe(method(showPanel:))]
        fn show(&self, button: &NSButton) {
            self.present(button.tag() as usize)
        }
    }
);
fn after(seconds: f64, f: impl Fn() + 'static) {
    let block = RcBlock::new(move |_| f());
    unsafe {
        NSTimer::scheduledTimerWithTimeInterval_repeats_block(seconds, false, &block);
    }
}
impl QuickAttachFixtureDelegate {
    fn setup(&self) {
        let mtm = self.mtm();
        let host = self.ivars();
        let window = &host.window;
        window.setTitle(&NSString::from_str("QuickAttach · 原生接收测试"));
        let view = window.contentView().unwrap();
        for (i, title) in LABELS.iter().enumerate() {
            let b = unsafe {
                NSButton::buttonWithTitle_target_action(
                    &NSString::from_str(title),
                    Some(self),
                    Some(sel!(showPanel:)),
                    mtm,
                )
            };
            b.setTag(i as isize);
            b.setFrame(rect(12. + 84. * i as f64, 320., 84., 34.));
            view.addSubview(&b);
        }
        let area = QuickAttachDropZone::alloc(mtm).set_ivars(Target {
            state: host.state.clone(),
            delivered: Cell::new(false),
        });
        let area: Retained<QuickAttachDropZone> =
            unsafe { msg_send![super(area),initWithFrame:rect(24.,124.,562.,168.)] };
        area.registerForDraggedTypes(&NSArray::from_slice(&[unsafe { NSPasteboardTypeFileURL }]));
        let hint = if host.state.pdf {
            "拖入测试 PDF　·　拒绝其他类型"
        } else {
            "将一个测试文件拖到这里　·　仅复制"
        };
        let label = NSTextField::labelWithString(&NSString::from_str(hint), mtm);
        label.setFrame(rect(20., 70., 522., 28.));
        label.setAlignment(NSTextAlignment::Center);
        area.addSubview(&label);
        view.addSubview(&area);
        host.state.status.setFrame(rect(28., 10., 550., 90.));
        view.addSubview(&host.state.status);
        window.center();
        let screens = NSScreen::screens(mtm);
        if flag("--secondary") {
            for i in 0..screens.count() {
                let screen = screens.objectAtIndex(i);
                if screen.frame().origin.x < 0. {
                    let f = screen.visibleFrame();
                    window.setFrameTopLeftPoint(NSPoint::new(
                        f.origin.x + f.size.width - 1120.,
                        f.origin.y + f.size.height - 32.,
                    ));
                    break;
                }
            }
        }
        if flag("--drag-check") {
            if let Some(screen) = screens.firstObject() {
                let f = screen.visibleFrame();
                window.setLevel(NSFloatingWindowLevel);
                window.setFrameTopLeftPoint(NSPoint::new(
                    f.origin.x + f.size.width / 2. - 65.,
                    f.origin.y + f.size.height - 56.,
                ));
            }
        }
        window.makeKeyAndOrderFront(None);
        #[allow(deprecated)]
        NSApplication::sharedApplication(mtm).activateIgnoringOtherApps(true);
        if flag("--probe") {
            self.probe(0)
        }
    }
    fn probe(&self, step: usize) {
        let Some(&mode) = PLAN.get(step) else {
            NSApplication::sharedApplication(self.mtm()).terminate(None);
            return;
        };
        report(&format!("panel {}", LABELS[mode]));
        self.present(mode);
        let delegate = self.retain();
        after(1.2, move || {
            let helper = std::env::current_exe().unwrap().with_file_name("Observer");
            let _ = std::process::Command::new(helper).status();
            let host = delegate.ivars();
            if mode == 6 {
                if let Some(sheet) = host.window.attachedSheet() {
                    host.window.endSheet(&sheet);
                }
            } else if let Some(panel) = host.panel.borrow().as_ref() {
                unsafe {
                    panel.cancel(None);
                }
            }
            let next = delegate.clone();
            after(0.35, move || next.probe(step + 1));
        });
    }
    fn present(&self, mode: usize) {
        let host = self.ivars();
        if mode == 6 {
            let alert = NSAlert::new(self.mtm());
            alert.setMessageText(&NSString::from_str(LABELS[mode]));
            alert.beginSheetModalForWindow_completionHandler(&host.window, None);
            return;
        }
        let open = (mode != 5).then(|| NSOpenPanel::openPanel(self.mtm()));
        let panel = match open.as_ref() {
            Some(p) => {
                p.setCanChooseFiles(mode != 4);
                p.setCanChooseDirectories(mode == 4);
                p.setAllowsMultipleSelection(mode == 3);
                if mode == 2 {
                    p.setAllowedContentTypes(&NSArray::from_slice(&[unsafe {
                        objc2_uniform_type_identifiers::UTTypePDF
                    }]));
                }
                Retained::into_super(p.clone())
            }
            None => NSSavePanel::savePanel(self.mtm()),
        };
        panel.setDirectoryURL(Some(&url(
            &host.state.receiver.corpus.join("Downloads"),
            true,
        )));
        host.panel.replace(Some(panel.clone()));
        let state = host.state.clone();
        let done = RcBlock::new(move |answer: NSModalResponse| {
            if answer != NSModalResponseOK {
                state.status.setStringValue(&NSString::from_str("已取消"));
            } else if let Some(p) = &open {
                let (message, _) = state.receiver.inspect(&p.URLs(), "确认");
                state.signal(&message);
            } else {
                state
                    .status
                    .setStringValue(&NSString::from_str("已确认保存位置，未写入"));
            }
        });
        if mode == 1 {
            panel.beginSheetModalForWindow_completionHandler(&host.window, &done);
        } else {
            panel.beginWithCompletionHandler(&done);
        }
    }
}
pub fn run(receiver: Receiver) {
    let mtm = MainThreadMarker::new().unwrap();
    let app = NSApplication::sharedApplication(mtm);
    let style =
        NSWindowStyleMask::Titled | NSWindowStyleMask::Closable | NSWindowStyleMask::Miniaturizable;
    let window = unsafe {
        NSWindow::initWithContentRect_styleMask_backing_defer(
            NSWindow::alloc(mtm),
            rect(0., 0., 610., 380.),
            style,
            NSBackingStoreType::Buffered,
            false,
        )
    };
    unsafe {
        window.setReleasedWhenClosed(false);
    }
    let status = NSTextField::wrappingLabelWithString(&NSString::from_str("等待操作"), mtm);
    let state = Rc::new(State {
        receiver,
        status,
        pdf: flag("--pdf-only"),
    });
    let delegate = QuickAttachFixtureDelegate::alloc(mtm).set_ivars(Host {
        state,
        window,
        panel: RefCell::new(None),
    });
    let delegate: Retained<QuickAttachFixtureDelegate> =
        unsafe { msg_send![super(delegate), init] };
    app.setDelegate(Some(ProtocolObject::from_ref(&*delegate)));
    app.setActivationPolicy(NSApplicationActivationPolicy::Regular);
    app.run();
}
