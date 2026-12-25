#[cfg(target_os = "macos")]
fn main() {
    quick_bridge::run_view_check()
}
#[cfg(not(target_os = "macos"))]
fn main() {
    panic!("The native dialog check requires macOS");
}
