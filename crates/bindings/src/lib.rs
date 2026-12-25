#[cfg(any(target_os = "macos", test))]
mod darwin;
mod picker;
mod portable;
use quick_core::Engine;
use std::ffi::{c_char, CStr, CString};

#[no_mangle]
pub extern "C" fn qa_create_v1() -> *mut Engine {
    Box::into_raw(Box::<Engine>::default())
}
/// # Safety
/// Pass an exclusive live handle and a NUL-terminated JSON string.
#[no_mangle]
pub unsafe extern "C" fn qa_request_v1(handle: *mut Engine, json: *const c_char) -> *mut c_char {
    if handle.is_null() || json.is_null() {
        return std::ptr::null_mut();
    }
    std::panic::catch_unwind(|| {
        (*handle)
            .request(CStr::from_ptr(json).to_bytes())
            .ok()
            .and_then(|r| CString::new(r.to_string()).ok())
            .map_or(std::ptr::null_mut(), CString::into_raw)
    })
    .unwrap_or(std::ptr::null_mut())
}
/// # Safety
/// Only free the string returned by qa_request_v1, once.
#[no_mangle]
pub unsafe extern "C" fn qa_free_v1(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s))
    }
}
/// # Safety
/// Destroy an owned handle exactly once, with no callers in flight.
#[no_mangle]
pub unsafe extern "C" fn qa_destroy_v1(h: *mut Engine) {
    if !h.is_null() {
        drop(Box::from_raw(h))
    }
}

#[cfg(all(target_os = "macos", feature = "view-check"))]
pub use darwin::run_view_check;

#[cfg(target_os = "macos")]
pub use darwin::{local, status_icon, HotKey};

#[cfg(target_os = "macos")]
pub use darwin::{needs_setup, suggestion_scope};

#[cfg(target_os = "macos")]
pub use darwin::dialog::monitor::{
    configure_monitor, dispose_monitor, monitor, workspace_event, Display, Presenter, Resolution,
};

#[cfg(all(target_os = "macos", feature = "fixtures"))]
pub use darwin::fixture_report;
