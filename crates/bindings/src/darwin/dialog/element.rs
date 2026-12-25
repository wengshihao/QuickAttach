//! Typed ownership of Accessibility and Core Foundation handles. All calls
//! happen on the picker worker. An owned value is a +1 reference. A failed
//! attribute read is never treated as an empty selection.
use super::super::tree::canonical;
use quick_core::placement::Rect;
use std::{
    cell::RefCell,
    collections::HashMap,
    ffi::c_void,
    ptr::{self, NonNull},
};

pub type Raw = *const c_void;
const UTF8: u32 = 0x08000100;
const SUCCESS: i32 = 0;
const CANNOT_COMPLETE: i32 = -25204;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRetain(value: Raw) -> Raw;
    fn CFRelease(value: Raw);
    fn CFGetTypeID(value: Raw) -> usize;
    fn CFEqual(a: Raw, b: Raw) -> u8;
    fn CFStringGetTypeID() -> usize;
    fn CFStringCreateWithBytes(
        alloc: Raw,
        bytes: *const u8,
        length: isize,
        encoding: u32,
        external: u8,
    ) -> Raw;
    fn CFStringGetLength(value: Raw) -> isize;
    fn CFStringGetCharacters(value: Raw, range: Range, out: *mut u16);
    fn CFAttributedStringGetTypeID() -> usize;
    fn CFAttributedStringGetString(value: Raw) -> Raw;
    fn CFArrayGetTypeID() -> usize;
    fn CFArrayGetCount(array: Raw) -> isize;
    fn CFArrayGetValueAtIndex(array: Raw, index: isize) -> Raw;
    fn CFArrayCreate(alloc: Raw, values: *const Raw, count: isize, callbacks: Raw) -> Raw;
    fn CFNumberGetTypeID() -> usize;
    fn CFNumberGetValue(value: Raw, kind: isize, out: *mut c_void) -> u8;
    fn CFNumberCreate(alloc: Raw, kind: isize, value: Raw) -> Raw;
    fn CFURLGetTypeID() -> usize;
    fn CFURLGetString(url: Raw) -> Raw;
    fn CFURLCopyFileSystemPath(url: Raw, style: isize) -> Raw;
    fn CFURLHasDirectoryPath(url: Raw) -> u8;
    static kCFBooleanTrue: Raw;
    static kCFBooleanFalse: Raw;
    static kCFTypeArrayCallBacks: u8;
}

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXUIElementGetTypeID() -> usize;
    fn AXUIElementCreateApplication(pid: i32) -> Raw;
    fn AXUIElementCopyAttributeValue(element: Raw, key: Raw, out: *mut Raw) -> i32;
    fn AXUIElementCopyAttributeValues(
        element: Raw,
        key: Raw,
        start: isize,
        count: isize,
        out: *mut Raw,
    ) -> i32;
    fn AXUIElementGetAttributeValueCount(element: Raw, key: Raw, count: *mut isize) -> i32;
    fn AXUIElementIsAttributeSettable(element: Raw, key: Raw, yes: *mut u8) -> i32;
    fn AXUIElementSetAttributeValue(element: Raw, key: Raw, value: Raw) -> i32;
    fn AXUIElementSetMessagingTimeout(element: Raw, seconds: f32) -> i32;
    fn AXUIElementCopyActionNames(element: Raw, out: *mut Raw) -> i32;
    fn AXUIElementCopyActionDescription(element: Raw, name: Raw, out: *mut Raw) -> i32;
    fn AXUIElementPerformAction(element: Raw, name: Raw) -> i32;
    fn AXValueGetTypeID() -> usize;
    fn AXValueGetValue(value: Raw, kind: u32, out: *mut c_void) -> bool;
}

#[repr(C)]
struct Range {
    start: isize,
    length: isize,
}

#[derive(Debug)]
struct Value(NonNull<c_void>);
impl Value {
    unsafe fn take(raw: Raw) -> Option<Self> {
        NonNull::new(raw.cast_mut()).map(Self)
    }
    unsafe fn borrow(raw: Raw) -> Option<Self> {
        if raw.is_null() {
            return None;
        }
        Self::take(CFRetain(raw))
    }
    fn copied(call: impl FnOnce(*mut Raw) -> i32) -> Option<Self> {
        let mut value = ptr::null();
        if call(&mut value) != SUCCESS {
            return None;
        }
        unsafe { Self::take(value) }
    }
    fn raw(&self) -> Raw {
        self.0.as_ptr()
    }
    fn kind(&self) -> usize {
        unsafe { CFGetTypeID(self.raw()) }
    }
    fn string(text: &str) -> Self {
        unsafe {
            Self::take(CFStringCreateWithBytes(
                ptr::null(),
                text.as_ptr(),
                text.len() as isize,
                UTF8,
                0,
            ))
        }
        .expect("valid UTF-8")
    }
    fn text(&self) -> Option<String> {
        unsafe {
            let raw = if self.kind() == CFStringGetTypeID() {
                self.raw()
            } else if self.kind() == CFAttributedStringGetTypeID() {
                CFAttributedStringGetString(self.raw())
            } else {
                return None;
            };
            let length = CFStringGetLength(raw);
            if !(0..=65536).contains(&length) {
                return None;
            }
            let mut text = vec![0u16; length as usize];
            CFStringGetCharacters(raw, Range { start: 0, length }, text.as_mut_ptr());
            String::from_utf16(&text).ok()
        }
    }
    fn boolean(&self) -> Option<bool> {
        unsafe {
            if self.raw() == kCFBooleanTrue {
                Some(true)
            } else if self.raw() == kCFBooleanFalse {
                Some(false)
            } else {
                None
            }
        }
    }
    fn integer(&self) -> Option<usize> {
        if let Some(b) = self.boolean() {
            return Some(usize::from(b));
        }
        unsafe {
            if self.kind() != CFNumberGetTypeID() {
                return None;
            }
            let mut result = 0i64;
            if CFNumberGetValue(self.raw(), 4, (&raw mut result).cast()) == 0 {
                return None;
            }
            result.try_into().ok()
        }
    }
    fn pair(&self, kind: u32) -> Option<[f64; 2]> {
        let mut pair = [0.0f64; 2];
        unsafe {
            if self.kind() != AXValueGetTypeID()
                || !AXValueGetValue(self.raw(), kind, pair.as_mut_ptr().cast())
            {
                return None;
            }
        }
        pair.iter().all(|n| n.is_finite()).then_some(pair)
    }
    fn array<T>(&self, limit: usize, map: impl Fn(Self) -> Option<T>) -> Option<Vec<T>> {
        unsafe {
            if self.kind() != CFArrayGetTypeID() {
                return None;
            }
            let count = (CFArrayGetCount(self.raw()) as usize).min(limit);
            (0..count)
                .map(|i| {
                    Self::borrow(CFArrayGetValueAtIndex(self.raw(), i as isize)).and_then(&map)
                })
                .collect()
        }
    }
}
impl Drop for Value {
    fn drop(&mut self) {
        unsafe { CFRelease(self.raw()) }
    }
}
impl Clone for Value {
    fn clone(&self) -> Self {
        unsafe { Self::borrow(self.raw()).unwrap() }
    }
}

thread_local! {
    // Only compile-time attribute names. Never cache values from a host.
    static KEYS: RefCell<HashMap<&'static str, Value>> = RefCell::new(HashMap::new());
}
fn key(name: &'static str) -> Raw {
    KEYS.with(|keys| {
        keys.borrow_mut()
            .entry(name)
            .or_insert_with(|| Value::string(name))
            .raw()
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Location {
    pub path: String,
    pub directory: bool,
}
impl Location {
    fn parse(value: &Value) -> Option<Self> {
        unsafe {
            if value.kind() != CFURLGetTypeID() {
                return None;
            }
            let absolute = Value::borrow(CFURLGetString(value.raw()))?.text()?;
            if !Self::local_url(&absolute) {
                return None;
            }
            let path = Value::take(CFURLCopyFileSystemPath(value.raw(), 0))?.text()?;
            if !path.starts_with('/') || path.chars().any(char::is_control) {
                return None;
            }
            Some(Self {
                path: canonical(&path).into_owned(),
                directory: CFURLHasDirectoryPath(value.raw()) != 0,
            })
        }
    }
    fn local_url(url: &str) -> bool {
        if url.contains(['?', '#']) {
            return false;
        }
        let Some(rest) = url.strip_prefix("file:") else {
            return false;
        };
        match rest.strip_prefix("//") {
            Some(path) => path.starts_with('/') || path.starts_with("localhost/"),
            None => rest.starts_with('/'),
        }
    }
    pub fn parent(&self) -> Option<&str> {
        let (prefix, _) = self.path.rsplit_once('/')?;
        Some(if prefix.is_empty() { "/" } else { prefix })
    }
}
#[derive(Clone, Debug)]
pub struct Element(Value);
impl PartialEq for Element {
    fn eq(&self, other: &Self) -> bool {
        unsafe { CFEqual(self.raw(), other.raw()) != 0 }
    }
}
impl Eq for Element {}

pub struct Response(i32);
impl Response {
    pub fn success(&self) -> bool {
        self.0 == SUCCESS
    }
    pub fn possible(&self) -> bool {
        matches!(self.0, SUCCESS | CANNOT_COMPLETE)
    }
}

impl Element {
    fn from(value: Value) -> Option<Self> {
        (value.kind() == unsafe { AXUIElementGetTypeID() }).then_some(Self(value))
    }
    pub unsafe fn borrowed(raw: Raw) -> Option<Self> {
        Self::from(Value::borrow(raw)?)
    }
    pub fn application(pid: i32) -> Option<Self> {
        let element = Self::from(unsafe { Value::take(AXUIElementCreateApplication(pid))? })?;
        element.timeout(0.14);
        Some(element)
    }
    pub fn raw(&self) -> Raw {
        self.0.raw()
    }
    pub fn timeout(&self, seconds: f32) {
        unsafe {
            AXUIElementSetMessagingTimeout(self.raw(), seconds);
        }
    }
    fn value(&self, attr: &'static str) -> Option<Value> {
        Value::copied(|p| unsafe { AXUIElementCopyAttributeValue(self.raw(), key(attr), p) })
    }
    pub fn text(&self, attr: &'static str) -> Option<String> {
        self.value(attr)?.text()
    }
    pub fn flag(&self, attr: &'static str) -> Option<bool> {
        let value = self.value(attr)?;
        value.boolean().or_else(|| match value.integer()? {
            0 => Some(false),
            1 => Some(true),
            _ => None,
        })
    }
    pub fn index(&self, attr: &'static str) -> Option<usize> {
        self.value(attr)?.integer()
    }
    pub fn one(&self, attr: &'static str) -> Option<Self> {
        Self::from(self.value(attr)?)
    }
    pub fn count(&self, attr: &'static str) -> Option<usize> {
        let mut n = 0;
        if unsafe { AXUIElementGetAttributeValueCount(self.raw(), key(attr), &mut n) } != SUCCESS {
            return None;
        }
        n.try_into().ok()
    }
    pub fn array(&self, attr: &'static str, count: usize) -> Option<Vec<Self>> {
        self.value(attr)?.array(count, Self::from)
    }
    pub fn many(&self, attr: &'static str, start: usize, count: usize) -> Vec<Self> {
        if count == 0 || start > isize::MAX as usize {
            return vec![];
        }
        Value::copied(|p| unsafe {
            AXUIElementCopyAttributeValues(self.raw(), key(attr), start as isize, count as isize, p)
        })
        .and_then(|a| a.array(count, Self::from))
        .unwrap_or_default()
    }
    pub fn children(&self, limit: usize) -> Vec<Self> {
        self.many("AXChildren", 0, limit)
    }
    pub fn role(&self) -> String {
        self.text("AXRole").unwrap_or_default()
    }
    pub fn id(&self) -> String {
        self.text("AXIdentifier").unwrap_or_default()
    }
    pub fn enabled(&self) -> bool {
        self.flag("AXEnabled") == Some(true)
    }
    pub fn rect(&self) -> Option<Rect> {
        let [x, y] = self.value("AXPosition")?.pair(1)?;
        let [width, height] = self.value("AXSize")?.pair(2)?;
        (width > 0. && height > 0.).then_some(Rect {
            x,
            y,
            width,
            height,
        })
    }
    pub fn url(&self) -> Option<Location> {
        Location::parse(&self.value("AXURL")?)
    }
    pub fn row_url(&self) -> Option<Location> {
        if let Some(url) = self.url() {
            return Some(url);
        }
        for cell in self.children(3) {
            if let Some(url) = cell.url() {
                return Some(url);
            }
            if let Some(url) = cell.children(5).iter().find_map(Self::url) {
                return Some(url);
            }
        }
        None
    }
    pub fn actions(&self) -> Vec<String> {
        Value::copied(|p| unsafe { AXUIElementCopyActionNames(self.raw(), p) })
            .and_then(|a| a.array(128, |s| s.text()))
            .unwrap_or_default()
    }
    pub fn description(&self, name: &str) -> Option<String> {
        let action = Value::string(name);
        Value::copied(|p| unsafe { AXUIElementCopyActionDescription(self.raw(), action.raw(), p) })?
            .text()
    }
    pub(super) fn perform(&self, name: &str) -> Response {
        let action = Value::string(name);
        Response(unsafe { AXUIElementPerformAction(self.raw(), action.raw()) })
    }
    pub fn writable(&self, attr: &'static str) -> bool {
        let mut flag = 0;
        unsafe {
            AXUIElementIsAttributeSettable(self.raw(), key(attr), &mut flag) == SUCCESS && flag != 0
        }
    }
    fn set(&self, attr: &'static str, value: Raw) -> Response {
        Response(unsafe { AXUIElementSetAttributeValue(self.raw(), key(attr), value) })
    }
    pub fn set_true(&self, attr: &'static str) -> Response {
        self.set(attr, unsafe { kCFBooleanTrue })
    }
    pub fn set_only(&self, attr: &'static str, row: &Self) -> Option<Response> {
        let list = unsafe {
            Value::take(CFArrayCreate(
                ptr::null(),
                &row.raw(),
                1,
                (&raw const kCFTypeArrayCallBacks).cast(),
            ))?
        };
        Some(self.set(attr, list.raw()))
    }
    pub fn scroll(&self, value: f64) -> bool {
        let Some(number) =
            (unsafe { Value::take(CFNumberCreate(ptr::null(), 13, (&raw const value).cast())) })
        else {
            return false;
        };
        self.set("AXValue", number.raw()).success()
    }
}

// The guide runs before AX access. WindowServer geometry is sufficient.
// Never request window names, screenshots, or the contents of Settings.
#[no_mangle]
pub extern "C" fn qa_settings_pid() -> i32 {
    objc2_app_kit::NSWorkspace::sharedWorkspace()
        .frontmostApplication()
        .filter(|app| {
            app.bundleIdentifier()
                .is_some_and(|id| id.to_string() == "com.apple.systempreferences")
        })
        .map_or(0, |app| app.processIdentifier())
}
#[no_mangle]
pub extern "C" fn qa_settings_window(pid: i32) -> Rect {
    if pid <= 0 || pid != qa_settings_pid() {
        return Rect::default();
    }
    settings_frame(pid).unwrap_or_default()
}
fn settings_frame(pid: i32) -> Option<Rect> {
    #[link(name = "CoreGraphics", kind = "framework")]
    unsafe extern "C" {
        fn CGWindowListCopyWindowInfo(options: u32, window: u32) -> Raw;
        fn CGRectMakeWithDictionaryRepresentation(dict: Raw, frame: *mut Rect) -> bool;
        static kCGWindowOwnerPID: Raw;
        static kCGWindowLayer: Raw;
        static kCGWindowBounds: Raw;
        fn CFDictionaryGetValue(dict: Raw, key: Raw) -> Raw;
        fn CFDictionaryGetTypeID() -> usize;
    }
    unsafe {
        // kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements
        let windows = Value::take(CGWindowListCopyWindowInfo(1 | 16, 0))?;
        if windows.kind() != CFArrayGetTypeID() {
            return None;
        }
        for i in 0..CFArrayGetCount(windows.raw()) {
            let dict = CFArrayGetValueAtIndex(windows.raw(), i);
            if dict.is_null() || CFGetTypeID(dict) != CFDictionaryGetTypeID() {
                continue;
            }
            let field = |key| Value::borrow(CFDictionaryGetValue(dict, key));
            if field(kCGWindowOwnerPID).and_then(|v| v.integer()) != Some(pid as usize)
                || field(kCGWindowLayer).and_then(|v| v.integer()) != Some(0)
            {
                continue;
            }
            let Some(bounds) = field(kCGWindowBounds) else {
                continue;
            };
            let mut frame = Rect::default();
            if bounds.kind() != CFDictionaryGetTypeID()
                || !CGRectMakeWithDictionaryRepresentation(bounds.raw(), &mut frame)
                || frame.width <= 100.
                || frame.height <= 100.
            {
                continue;
            }
            // A smaller frontmost Settings panel may be an authentication dialog.
            return (frame.width >= 540. && frame.height >= 380.).then_some(frame);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn typed_cf_values_never_substitute_an_unrelated_attribute() {
        let text = Value::string("一种📎.pdf");
        assert_eq!(text.text().as_deref(), Some("一种📎.pdf"));
        assert!(text.boolean().is_none() && text.integer().is_none());
        assert!(Element::from(text.clone()).is_none());
        assert!(Location::parse(&text).is_none());
        assert!(text.pair(1).is_none());
        let flag = unsafe { Value::borrow(kCFBooleanFalse).unwrap() };
        assert_eq!(flag.boolean(), Some(false));
        assert_eq!(flag.integer(), Some(0));
    }
    #[test]
    fn only_absolute_local_file_references_are_eligible() {
        for url in ["file:///tmp/a%23b.pdf", "file://localhost/a", "file:/a"] {
            assert!(Location::local_url(url));
        }
        for url in [
            "file://server/share",
            "file:relative",
            "file:///tmp/a?x",
            "file:///tmp/a#x",
            "https://x/",
        ] {
            assert!(!Location::local_url(url));
        }
    }
}

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFURLCreateFromFileSystemRepresentation(
        allocator: Raw,
        bytes: *const u8,
        len: isize,
        folder: u8,
    ) -> Raw;
    fn CFURLCopyResourcePropertyForKey(url: Raw, key: Raw, out: *mut Raw, err: *mut Raw) -> u8;
    static kCFURLLocalizedNameKey: Raw;
    static kCFURLVolumeNameKey: Raw;
}

pub(super) fn folder_labels(path: &str, volume: bool) -> Vec<String> {
    let mut labels = vec![];
    unsafe {
        let Some(url) = Value::take(CFURLCreateFromFileSystemRepresentation(
            ptr::null(),
            path.as_ptr(),
            path.len() as isize,
            1,
        )) else {
            return labels;
        };
        for key in [kCFURLLocalizedNameKey, kCFURLVolumeNameKey]
            .into_iter()
            .take(if volume { 2 } else { 1 })
        {
            let mut result = ptr::null();
            if CFURLCopyResourcePropertyForKey(url.raw(), key, &mut result, ptr::null_mut()) != 0 {
                if let Some(name) = Value::take(result).and_then(|v| v.text()) {
                    labels.push(name);
                }
            }
        }
    }
    labels
}

/// Deliver AX notifications only on the main run loop. No UI object crosses
/// into the registration queue. A detached observer can finish registration
/// without retaining the owner or sending another signal.
pub(super) mod observation {
    use super::*;
    use std::rc::Rc;
    use std::sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    };

    type Notify = unsafe extern "C" fn(Raw, Raw, Raw, *mut c_void);
    type Callback = Rc<dyn Fn(Raw)>;
    #[link(name = "ApplicationServices", kind = "framework")]
    unsafe extern "C" {
        fn AXObserverCreate(pid: i32, notify: Notify, out: *mut Raw) -> i32;
        fn AXObserverAddNotification(obs: Raw, app: Raw, name: Raw, context: *mut c_void) -> i32;
        fn AXObserverGetRunLoopSource(obs: Raw) -> Raw;
        fn AXIsProcessTrusted() -> u8;
    }
    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFRunLoopGetMain() -> Raw;
        fn CFRunLoopAddSource(run_loop: Raw, source: Raw, mode: Raw);
        fn CFRunLoopRemoveSource(run_loop: Raw, source: Raw, mode: Raw);
        static kCFRunLoopCommonModes: Raw;
        fn dispatch_get_global_queue(priority: isize, flags: usize) -> Raw;
        fn dispatch_async_f(
            queue: Raw,
            context: *mut c_void,
            task: unsafe extern "C" fn(*mut c_void),
        );
    }
    thread_local! {
        static HANDLERS:RefCell<HashMap<Raw,Callback>>=RefCell::new(HashMap::new());
    }

    unsafe extern "C" fn notify(observer: Raw, element: Raw, name: Raw, _: *mut c_void) {
        let callback = HANDLERS.with(|handlers| handlers.borrow().get(&observer).cloned());
        if let Some(callback) = callback {
            // Copy before calling out. A foreground change can detach the observer here.
            let destroyed = if CFEqual(name, key("AXUIElementDestroyed")) != 0 {
                element
            } else {
                ptr::null()
            };
            callback(destroyed);
        }
    }

    struct Registration {
        observer: Value,
        pid: i32,
        closed: Arc<AtomicBool>,
    }
    unsafe extern "C" fn register(ptr: *mut c_void) {
        let task = Box::from_raw(ptr.cast::<Registration>());
        if task.closed.load(Ordering::Acquire) || AXIsProcessTrusted() == 0 {
            return;
        }
        let Some(app) = Element::application(task.pid) else {
            return;
        };
        app.timeout(0.15);
        for event in [
            "AXFocusedWindowChanged",
            "AXMainWindowChanged",
            "AXSheetCreated",
            "AXWindowCreated",
            "AXUIElementDestroyed",
            "AXMoved",
            "AXResized",
        ] {
            if task.closed.load(Ordering::Acquire) {
                break;
            }
            // Notification support is optional. The ordinary foreground
            // polling deadline remains armed for any unsupported event.
            AXObserverAddNotification(task.observer.raw(), app.raw(), key(event), ptr::null_mut());
        }
    }

    pub struct Observer {
        observer: Value,
        closed: Arc<AtomicBool>,
    }
    impl Drop for Observer {
        fn drop(&mut self) {
            self.closed.store(true, Ordering::Release);
            let obs = self.observer.raw();
            HANDLERS.with(|handlers| handlers.borrow_mut().remove(&obs));
            unsafe {
                CFRunLoopRemoveSource(
                    CFRunLoopGetMain(),
                    AXObserverGetRunLoopSource(obs),
                    kCFRunLoopCommonModes,
                )
            }
        }
    }

    // Start and stop on the main thread. The callback receives a borrowed
    // element only for destroy notifications and cannot keep a worker alive.
    pub unsafe fn listen(pid: i32, callback: Callback) -> Option<Observer> {
        if pid <= 0 || AXIsProcessTrusted() == 0 {
            return None;
        }
        let observer = Value::copied(|out| AXObserverCreate(pid, notify, out))?;
        let obs = observer.raw();
        let source = AXObserverGetRunLoopSource(obs);
        if source.is_null() {
            return None;
        }
        let closed = Arc::new(AtomicBool::new(false));
        let task = Box::new(Registration {
            observer: observer.clone(),
            pid,
            closed: closed.clone(),
        });
        HANDLERS.with(|handlers| handlers.borrow_mut().insert(obs, callback));
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
        dispatch_async_f(
            dispatch_get_global_queue(0, 0),
            Box::into_raw(task).cast(),
            register,
        );
        Some(Observer { observer, closed })
    }
}
