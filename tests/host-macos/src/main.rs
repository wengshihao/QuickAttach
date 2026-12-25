//! A separate AppKit process for synthetic files. It shares no picker
//! implementation, staging area, Accessibility session or in-memory catalog.
#[cfg(target_os = "macos")]
mod receiver;
#[cfg(target_os = "macos")]
mod window;
#[cfg(target_os = "macos")]
fn main() {
    objc2::rc::autoreleasepool(|_| {
        let mut args = std::env::args_os().skip(1);
        let corpus = std::path::PathBuf::from(
            args.next()
                .unwrap_or_else(|| "tests/fixtures/generated".into()),
        );
        let args: Vec<_> = args.collect();
        let receiver = receiver::Receiver::new(corpus);
        match args.as_slice() {
            [arg] if arg == "--check-url" => receiver.check_urls(),
            [arg, name, folder] if arg == "--delayed-image" => {
                receiver.delayed(name, folder.as_ref())
            }
            _ => window::run(receiver),
        }
    });
}
#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("FixtureHost requires macOS");
    std::process::exit(1)
}
