import AppKit
import ApplicationServices
import Shared

/// Opt-in native integration test. Its test-only Probe can address only this
/// process. No browser, persistent user sources, uploads or confirmation.
func runPickerViewCheck() {
  guard CommandLine.arguments.count == 2,
    let requested = PickerPane.Kind(rawValue: CommandLine.arguments[1]),
    AXIsProcessTrusted()
  else {
    print("Provide a view identifier and grant the test app Accessibility access.")
    exit(2)
  }
  let fm = FileManager.default
  let base = Bundle.main.bundleURL.deletingLastPathComponent()
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  let folder = base.appendingPathComponent("Project", isDirectory: true)
  try! fm.createDirectory(at: folder, withIntermediateDirectories: true)
  let root = Source(id: "test", url: base)!
  let nested = root.child(folder)!
  let names = ["Report.txt", "Second.txt"]
  let files = names.enumerated().map { i, name -> File in
    let url = folder.appendingPathComponent(name)
    try! Data([UInt8(i)]).write(to: url)
    try! Data([3]).write(to: base.appendingPathComponent(name))
    return File(source: nested, url: url)!
  }
  let panel = NSOpenPanel()
  panel.directoryURL = base
  panel.title = "QuickAttach View Check"
  panel.message = requested.rawValue
  panel.prompt = "Open"
  panel.allowsMultipleSelection = true
  application.setActivationPolicy(.regular)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 860, height: 560),
    styleMask: [.titled, .closable], backing: .buffered, defer: false)
  window.title = "QuickAttach View Check"
  window.center()
  window.makeKeyAndOrderFront(nil)
  var passed = false
  panel.beginSheetModal(for: window) { result in
    try? fm.removeItem(at: base)
    exit(result == .cancel && passed ? 0 : 1)
  }
  application.activate(ignoringOtherApps: true)
  DispatchQueue.main.asyncAfter(deadline: .now() + 100) { panel.cancel(nil) }
  DispatchQueue.global().async {
    Thread.sleep(forTimeInterval: 0.9)
    let probe = Probe()
    probe.diagnostics = true
    var initial: UploadTarget?
    var last = ""
    while initial == nil {
      Thread.sleep(forTimeInterval: 0.15)
      if let t = probe.target(getpid()), let pane = t.pane {
        if last != pane.kind.rawValue {
          last = pane.kind.rawValue
          print("Native view", last, "requested", requested.rawValue)
          fflush(stdout)
        }
        if pane.kind == requested && t.eligible(attached: false) {
          initial = t
        }
      }
    }
    var ok = true
    print("Ready", PickerRules.directory(files[0]) != nil, DirectoryRoute(files[0]) != nil)
    if let app = probe.app, let focus = AX.one(app, "AXFocusedUIElement") {
      print(
        "Focus", AX.role(focus),
        AX.one(focus, "AXTopLevelUIElement").map { CFEqual($0, initial!.sheet) } ?? false)
    }
    for (index, file) in files.enumerated() {
      let result = probe.choose(file, from: initial!, valid: { true }, progress: { _ in })
      let exact = DispatchQueue.main.sync {
        panel.isVisible && panel.urls.count == 1 && PickerRules.matches(panel.urls[0], file: file)
      }
      let current = probe.target(getpid())
      let unchanged = current?.same(initial!) == true && current?.pane?.kind == requested
      print(
        requested.rawValue, index == 0 ? "nested" : "replace", result, "NSOpenPanelURL", exact,
        "view preserved", unchanged)
      fflush(stdout)
      if result != .verified || !exact || !unchanged {
        if let current, let pane = current.pane {
          print(
            "Readback", AX.enabled(current.ok), pane.selection?.count as Any,
            AX.canSet(pane.container, "AXSelectedChildren"), file.valid())
          for row in pane.items(4) where AX.rowURL(row)?.path == file.url.path {
            print(
              "Bound item", AX.role(row), AX.value(row, "AXEnabled") as? Bool as Any,
              AX.many(row).map {
                (
                  AX.role($0), AX.value($0, "AXSelected") as? Bool,
                  AX.value($0, "AXEnabled") as? Bool
                )
              })
          }
        }
        ok = false
        break
      }
    }
    DispatchQueue.main.sync {
      passed = ok
      panel.cancel(nil)
    }
  }
  application.run()
}
