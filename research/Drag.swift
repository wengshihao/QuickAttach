import AppKit
import Shared

// Same Row, source and drag loop as the release target. Only staging differs.
func runDragCheck(_ app: App) {
  let base = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("fixtures/generated")
  app.grants = ["Downloads", "Exports"].compactMap { Grant(base.appendingPathComponent($0)) }
  let callback = app.index.update
  var staged = false
  app.index.update = { rows, errors, epoch, origin, explicit in
    callback?(rows, errors, epoch, origin, explicit)
    guard !staged, rows.count == 4, let screen = NSScreen.screens.first else { return }
    staged = true
    app.show()
    app.panel.setFrameTopLeftPoint(
      NSPoint(x: screen.visibleFrame.midX - 509, y: screen.visibleFrame.maxY - 56))
  }
  app.configure()
}
