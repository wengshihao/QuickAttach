//! The process starts here. AppKit's delegate and event loop belong to Rust.
#[cfg(target_os = "macos")]
mod macos;

#[cfg(target_os = "macos")]
fn main() {
    let mtm = objc2::MainThreadMarker::new().expect("AppKit main thread");
    objc2::rc::autoreleasepool(|_| macos::run(mtm));
}

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("QuickAttach requires the macOS desktop backend.");
    std::process::exit(1);
}
