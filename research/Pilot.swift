import AppKit
import ApplicationServices
import Shared

func runPilot(_ app: App) {
  let base = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("fixtures/generated/Picker")
  app.grants = [Grant(base, includesSubfolders: false)].compactMap { $0 }
  guard app.grants.count == 1 else {
    print("Pilot missing fixtures")
    app.quit()
    return
  }
  app.configure()
  app.status.button?.title = "实测"
  app.status.button?.toolTip = "QuickAttach Pilot · 只用合成来源"
  app.status.button?.imagePosition = .imageLeading
  var previous: Bool?
  func check() {
    let trusted = AXIsProcessTrusted()
    guard previous != trusted else { return }
    previous = trusted
    print("Pilot trust=\(trusted)")
    fflush(stdout)
    if trusted { app.attachment.start() } else { app.attachment.stop() }
  }
  check()
  Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in check() }
}
