//! NSApplication owns the run loop. Its single Rust delegate owns the menu,
//! shortcuts, workspace notifications, trust transitions and launch policy.
//! The window controller is a consumer of desktop events, never a delegate
//! of NSApplication or the owner of a second event loop.
mod menu;
mod windows;
use block2::RcBlock;
use objc2::{
    define_class, msg_send,
    rc::{Retained, Weak},
    runtime::{Bool, ProtocolObject, Sel},
    sel, DefinedClass, MainThreadMarker, MainThreadOnly,
};
use objc2_app_kit::*;
use objc2_foundation::{
    NSNotification, NSObject, NSObjectProtocol, NSRunLoop, NSRunLoopCommonModes, NSString, NSTimer,
    NSUserDefaults,
};
use quick_bridge::HotKey;
use quick_core::activation::Scope;
use std::cell::{Cell, OnceCell, RefCell};
use windows::QAWindows;

const LAB: Option<&str> = option_env!("QA_LAB_NAME");
const ACCESS_HISTORY: &str = "hadBrowserAccess";
fn key(value: &str) -> Retained<NSString> {
    NSString::from_str(value)
}

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXIsProcessTrusted() -> u8;
}

struct Desktop {
    windows: Retained<QAWindows>,
    status: OnceCell<Retained<NSStatusItem>>,
    hot: RefCell<Option<HotKey>>,
    settings: Retained<NSUserDefaults>,
    maintenance: OnceCell<Retained<NSTimer>>,
    access: RefCell<Option<Retained<NSTimer>>>,
    last_trust: Cell<bool>,
    listen_for_activation: Cell<bool>,
}

define_class!(
    #[unsafe(super=NSObject)]
    #[thread_kind=MainThreadOnly]
    #[ivars=Desktop]
    struct QuickAttachDesktop;

    unsafe impl NSObjectProtocol for QuickAttachDesktop {}
    unsafe impl NSApplicationDelegate for QuickAttachDesktop {
        #[unsafe(method(applicationDidFinishLaunching:))]
        fn did_launch(&self, _notification: &NSNotification) {
            self.launch();
        }
        #[unsafe(method(applicationShouldHandleReopen:hasVisibleWindows:))]
        fn reopen(&self, _app: &NSApplication, _visible: bool) -> bool {
            let windows = &self.ivars().windows;
            if !windows.showing() {
                windows.show_files();
            }
            true
        }
        #[unsafe(method(applicationShouldTerminate:))]
        fn permit_quit(&self, _app: &NSApplication) -> NSApplicationTerminateReply {
            if self.ivars().windows.installing() {
                NSApplicationTerminateReply::TerminateCancel
            } else {
                NSApplicationTerminateReply::TerminateNow
            }
        }
        #[unsafe(method(applicationWillTerminate:))]
        fn shutdown(&self, _notification: &NSNotification) {
            let desktop = self.ivars();
            if let Some(timer) = desktop.maintenance.get() {
                timer.invalidate();
            }
            self.stop_polling();
            unsafe {
                NSWorkspace::sharedWorkspace()
                    .notificationCenter()
                    .removeObserver(self);
            }
            unsafe {
                objc2_foundation::NSNotificationCenter::defaultCenter().removeObserver(self);
            }
            desktop.hot.borrow_mut().take();
            quick_bridge::dispose_monitor();
            desktop.windows.finish();
        }
    }
    impl QuickAttachDesktop {
        #[unsafe(method(statusClick:))]
        fn click(&self, _sender: &NSStatusBarButton) {
            self.open_status();
        }
        #[unsafe(method(showAbout:))]
        fn about_action(&self, _sender: &NSMenuItem) {
            self.about();
        }
        #[unsafe(method(checkPermission:))]
        fn check_permission(&self, _timer: &NSTimer) {
            self.refresh_access();
        }
        #[unsafe(method(workspaceChanged:))]
        fn changed_workspace(&self, note: &NSNotification) {
            let name = note.name();
            unsafe {
                if self.ivars().listen_for_activation.get()
                    && *name == *NSWorkspaceDidActivateApplicationNotification
                {
                    self.refresh_access();
                }
                quick_bridge::workspace_event(
                    *name == *NSWorkspaceActiveSpaceDidChangeNotification,
                    *name != *NSWorkspaceDidTerminateApplicationNotification,
                );
            }
        }
        #[unsafe(method(screenChanged:))]
        fn changed_screen(&self, _note: &NSNotification) {
            quick_bridge::workspace_event(true, false);
        }
        #[unsafe(method(maintenance:))]
        fn clean(&self, _timer: &NSTimer) {
            self.ivars().windows.maintenance();
        }
        #[unsafe(method(volumeChanged:))]
        fn changed(&self, note: &NSNotification) {
            self.ivars().windows.wake(note);
        }
    }
);

impl QuickAttachDesktop {
    fn launch(&self) {
        let app = NSApplication::sharedApplication(self.mtm());
        app.setActivationPolicy(NSApplicationActivationPolicy::Accessory);
        let desktop = self.ivars();
        let windows = &desktop.windows;
        let interactive = matches!(LAB, None | Some("Pilot" | "Drag" | "Bench"));
        if interactive {
            self.install_status();
            let target = Weak::from_retained(windows);
            desktop.hot.replace(Some(HotKey::new(
                move || {
                    if let Some(window) = target.load() {
                        window.toggle();
                    }
                },
                self.mtm(),
            )));
        }
        let owner = Weak::new(self);
        let register = RcBlock::new(move |index: isize| -> Bool {
            let Some(owner) = owner.load() else {
                return Bool::NO;
            };
            let mut binding = owner.ivars().hot.borrow_mut();
            Bool::new(binding.as_mut().is_none_or(|hot| hot.select(index)))
        });
        let owner = Weak::new(self);
        let update = RcBlock::new(move || {
            if let Some(owner) = owner.load() {
                owner.refresh_access();
            }
        });
        let pilot = LAB == Some("Pilot");
        quick_bridge::monitor(
            self.mtm(),
            windows::Panels(windows.suggestions()),
            pilot,
            pilot || std::env::args_os().any(|v| v == "--picker-diagnostics"),
        );
        windows.prepare(&register, &update);
        windows.register();
        let center = NSWorkspace::sharedWorkspace().notificationCenter();
        unsafe {
            if LAB.is_none() || pilot {
                for name in [
                    NSWorkspaceDidActivateApplicationNotification,
                    NSWorkspaceActiveSpaceDidChangeNotification,
                    NSWorkspaceDidWakeNotification,
                    NSWorkspaceDidTerminateApplicationNotification,
                ] {
                    center.addObserver_selector_name_object(
                        self,
                        sel!(workspaceChanged:),
                        Some(name),
                        None,
                    );
                }
                objc2_foundation::NSNotificationCenter::defaultCenter()
                    .addObserver_selector_name_object(
                        self,
                        sel!(screenChanged:),
                        Some(NSApplicationDidChangeScreenParametersNotification),
                        None,
                    );
            }
            for name in [
                NSWorkspaceDidWakeNotification,
                NSWorkspaceDidMountNotification,
            ] {
                center.addObserver_selector_name_object(
                    self,
                    sel!(volumeChanged:),
                    Some(name),
                    None,
                );
            }
        }
        #[cfg(feature = "lab")]
        {
            windows.exercise();
            if pilot {
                self.refresh_access();
            }
        }
        #[cfg(not(feature = "lab"))]
        self.daily();
    }

    #[cfg(not(feature = "lab"))]
    fn daily(&self) {
        let desktop = self.ivars();
        let windows = &desktop.windows;
        windows.maintenance();
        let _ = desktop
            .maintenance
            .set(self.timer(3600., sel!(maintenance:)));
        if quick_bridge::needs_setup(&desktop.settings) {
            windows.welcome();
        } else {
            windows.load_sources();
            self.refresh_access();
            let scope = quick_bridge::suggestion_scope(&desktop.settings);
            let enabled = scope != Scope::Off;
            let trusted = desktop.last_trust.get();
            if std::env::args_os().any(|v| v == "--updated") {
                if enabled && !trusted && std::env::args_os().any(|v| v == "--previously-trusted") {
                    desktop.settings.setBool_forKey(true, &key(ACCESS_HISTORY));
                    windows.preferences();
                }
            } else if !enabled || !windows.has_sources() || !trusted {
                windows.show_files();
            }
        }
        windows.schedule_updates();
    }

    fn timer(&self, seconds: f64, action: Sel) -> Retained<NSTimer> {
        // AppKit common modes continue while the pointer tracks a menu.
        unsafe {
            let timer = NSTimer::timerWithTimeInterval_target_selector_userInfo_repeats(
                seconds, self, action, None, true,
            );
            timer.setTolerance((seconds / 4.).min(30.));
            NSRunLoop::mainRunLoop().addTimer_forMode(&timer, NSRunLoopCommonModes);
            timer
        }
    }
    fn stop_polling(&self) {
        if let Some(timer) = self.ivars().access.take() {
            timer.invalidate();
        }
    }

    fn refresh_access(&self) {
        // Never poll real privacy settings in an offline harness.
        if LAB == Some("Pilot") {
            let allowed = unsafe { AXIsProcessTrusted() != 0 };
            if self.ivars().last_trust.replace(allowed) != allowed
                || self.ivars().access.borrow().is_none()
            {
                println!("Pilot trust={allowed}");
            }
            quick_bridge::configure_monitor(if allowed { Scope::Safari } else { Scope::Off });
            if self.ivars().access.borrow().is_none() {
                self.ivars()
                    .access
                    .replace(Some(self.timer(1.5, sel!(checkPermission:))));
            }
            return;
        }
        if LAB.is_some() {
            return;
        }
        let desktop = self.ivars();
        let scope = quick_bridge::suggestion_scope(&desktop.settings);
        let enabled = scope != Scope::Off;
        let allowed = enabled && unsafe { AXIsProcessTrusted() != 0 };
        if allowed && !desktop.last_trust.get() {
            desktop.settings.setBool_forKey(true, &key(ACCESS_HISTORY));
        }
        desktop.last_trust.set(allowed);
        desktop.listen_for_activation.set(enabled && !allowed);
        if !enabled {
            self.stop_polling();
        } else if desktop.access.borrow().is_none() {
            desktop
                .access
                .replace(Some(self.timer(2., sel!(checkPermission:))));
        }
        desktop.windows.access(allowed);
        quick_bridge::configure_monitor(if allowed { scope } else { Scope::Off });
    }
}

pub fn run(mtm: MainThreadMarker) {
    let app = NSApplication::sharedApplication(mtm);
    let state = Desktop {
        windows: QAWindows::new(mtm),
        settings: NSUserDefaults::standardUserDefaults(),
        status: OnceCell::new(),
        hot: RefCell::new(None),
        maintenance: OnceCell::new(),
        access: RefCell::new(None),
        last_trust: Cell::new(false),
        listen_for_activation: Cell::new(false),
    };
    let allocated = QuickAttachDesktop::alloc(mtm).set_ivars(state);
    let delegate: Retained<QuickAttachDesktop> = unsafe { msg_send![super(allocated), init] };
    app.setDelegate(Some(ProtocolObject::from_ref(&*delegate)));
    app.run();
    app.setDelegate(None);
}
