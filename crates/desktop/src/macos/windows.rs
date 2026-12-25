//! Typed AppKit window endpoints. Methods run on the main thread.
use block2::DynBlock;
use objc2::MainThreadOnly;
use objc2::{extern_class, extern_methods, rc::Retained, runtime::Bool, MainThreadMarker};
use objc2_foundation::{NSNotification, NSObject, NSString};

extern_class!(
    #[unsafe(super(NSObject))]
    #[thread_kind=MainThreadOnly]
    pub(super) struct QAWindows;
);

impl QAWindows {
    extern_methods!(
        #[unsafe(method(new))]
        pub fn new(mtm: MainThreadMarker) -> Retained<Self>;
        #[unsafe(method(prepareWithHotKey:access:))]
        pub fn prepare(
            &self,
            register: &DynBlock<dyn Fn(isize) -> Bool>,
            access: &DynBlock<dyn Fn()>,
        );
        #[unsafe(method(register))]
        pub fn register(&self);
        #[unsafe(method(showFiles))]
        pub fn show_files(&self);
        #[unsafe(method(showing))]
        pub fn showing(&self) -> bool;
        #[unsafe(method(installing))]
        pub fn installing(&self) -> bool;
        #[unsafe(method(toggle))]
        pub fn toggle(&self);
        #[unsafe(method(maintenance))]
        pub fn maintenance(&self);
        #[unsafe(method(wake:))]
        pub fn wake(&self, note: &NSNotification);
        #[unsafe(method(accessState:))]
        pub fn access(&self, trusted: bool);
        #[unsafe(method(finish))]
        pub fn finish(&self);
        #[unsafe(method(updatesAvailable))]
        pub fn updates_available(&self) -> bool;
        #[unsafe(method(updateVersion))]
        pub fn update_version(&self) -> Option<Retained<NSString>>;
        #[cfg(feature = "lab")]
        #[unsafe(method(exercise))]
        pub fn exercise(&self);
        #[cfg(not(feature = "lab"))]
        #[unsafe(method(hasSources))]
        pub fn has_sources(&self) -> bool;
        #[cfg(not(feature = "lab"))]
        #[unsafe(method(welcome))]
        pub fn welcome(&self);
        #[cfg(not(feature = "lab"))]
        #[unsafe(method(loadSources))]
        pub fn load_sources(&self);
        #[cfg(not(feature = "lab"))]
        #[unsafe(method(scheduleUpdates))]
        pub fn schedule_updates(&self);
        #[cfg(not(feature = "lab"))]
        #[unsafe(method(preferences))]
        pub fn preferences(&self);
    );
}

use quick_bridge::{Display, Presenter, Resolution};
use std::{ffi::c_void, ptr};

extern_class!(
    #[unsafe(super(NSObject))]
    #[thread_kind=MainThreadOnly]
    pub(super) struct QASuggestions;
);
impl QAWindows {
    extern_methods!(
        #[unsafe(method(attachment))]
        pub fn suggestions(&self) -> Retained<QASuggestions>;
    );
}
impl QASuggestions {
    extern_methods!(
        #[unsafe(method(dragging))]
        fn dragging(&self) -> bool;
        #[unsafe(method(canShow))]
        fn can_show(&self) -> bool;
        #[unsafe(method(canFollow))]
        fn can_follow(&self) -> bool;
        #[unsafe(method(empty))]
        fn empty(&self) -> bool;
        #[unsafe(method(reconcile))]
        fn reconcile(&self);
        #[unsafe(method(discardWindow))]
        fn discard(&self);
        #[unsafe(method(renderSuggestion:phase:))]
        unsafe fn render(&self, value: *const c_void, phase: isize);
        #[unsafe(method(selectionResult:))]
        unsafe fn complete(&self, value: *const c_void);
    );
}

pub(super) struct Panels(pub Retained<QASuggestions>);
impl Presenter for Panels {
    fn dragging(&self) -> bool {
        self.0.dragging()
    }
    fn can_show(&self) -> bool {
        self.0.can_show()
    }
    fn can_follow(&self) -> bool {
        self.0.can_follow()
    }
    fn empty(&self) -> bool {
        self.0.empty()
    }
    fn reconcile(&self) {
        self.0.reconcile();
    }
    fn remove(&self) {
        self.0.discard();
    }
    fn prepare(&self, target: &Display) {
        unsafe {
            self.0.render(ptr::from_ref(target).cast(), 0);
        }
    }
    fn present(&self, target: &Display) {
        unsafe {
            self.0.render(ptr::from_ref(target).cast(), 1);
        }
    }
    fn update(&self, target: &Display) {
        unsafe {
            self.0.render(ptr::from_ref(target).cast(), 2);
        }
    }
    fn report(&self, result: &Resolution) {
        unsafe {
            self.0.complete(ptr::from_ref(result).cast());
        }
    }
}
