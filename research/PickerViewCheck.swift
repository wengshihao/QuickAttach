import AppKit
import ApplicationServices
import Shared

/// Opt-in native integration test. Its test-only Probe can address only this
/// process. No browser, persistent user sources, uploads or confirmation.
func runPickerViewCheck() {
  let scrolling = CommandLine.arguments.last == "--scroll"
  let mixed = CommandLine.arguments.last == "--mixed"
  guard CommandLine.arguments.count == (scrolling || mixed ? 3 : 2),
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
  let names =
    scrolling
    ? (0..<120).map { String(format: "Report-%03d.txt", $0) }
    : ["Report.txt", "Second.txt"]
  let files = names.enumerated().map { i, name -> File in
    let url = folder.appendingPathComponent(name)
    try! Data([UInt8(i)]).write(to: url)
    if !scrolling { try! Data([3]).write(to: base.appendingPathComponent(name)) }
    return File(source: nested, url: url)!
  }
  // After selecting an ordinary file, move into one child and then to its
  // sibling. Returning to Project can leave the previous folder highlighted.
  // Same basename, different bytes: only the full NSOpenPanel URL counts.
  let siblings: [File] = scrolling ? [] : ["figures", "listings"].enumerated().map { i, name in
    let directory = folder.appendingPathComponent(name, isDirectory: true)
    try! fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let item = directory.appendingPathComponent("Example.tex")
    try! Data([UInt8(i + 5)]).write(to: item)
    return File(source: nested.child(directory)!, url: item)!
  }
  let panel = NSOpenPanel()
  panel.directoryURL = scrolling ? folder : base
  panel.title = "QuickAttach View Check"
  panel.message = requested.rawValue
  panel.prompt = "Open"
  panel.allowsMultipleSelection = true
  // A mixed dialog starts with OK enabled and no selected file. Exercise
  // both cross-directory selection and replacing a file in the same folder.
  panel.canChooseFiles = true
  panel.canChooseDirectories = mixed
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
    var initial: SuggestionTarget?
    var last = ""
    while initial == nil {
      Thread.sleep(forTimeInterval: 0.15)
      if let t = probe.target(getpid()), let pane = t.pane {
        if last != pane.kind.rawValue {
          last = pane.kind.rawValue
          print("Native view", last, "requested", requested.rawValue)
          fflush(stdout)
        }
        if pane.kind == requested && t.eligible(attached: false)
          && (!mixed || (t.ok.map(AX.enabled) == true && pane.selection?.isEmpty == true))
        {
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
    // Use the actual order of the panel, independent of the user's sort settings.
    let cases =
      scrolling ? [("down", 115), ("up", 3), ("nearby", 4)]
      : [("nested", 0), ("replace", 1), ("child", 2), ("sibling", 3)]
    for (name, index) in cases {
      let file: File
      if scrolling {
        guard let row = initial?.pane?.items(1, start: index).first,
          let filename = requested == .icons ? AX.id(row) : AX.rowURL(row)?.lastPathComponent,
          let testFile = files.first(where: { $0.name == filename })
        else {
          print("Missing test item", index)
          ok = false
          break
        }
        file = testFile
      } else {
        file = (files + siblings)[index]
      }
      let before =
        scrolling ? probe.target(getpid())?.pane.flatMap { viewport($0, at: index) } : nil
      let result = probe.choose(file, from: initial!, valid: { true })
      if scrolling { Thread.sleep(forTimeInterval: 0.2) }
      let exact = DispatchQueue.main.sync {
        panel.isVisible && panel.urls.count == 1 && PickerRules.matches(panel.urls[0], file: file)
      }
      let current = probe.target(getpid())
      let unchanged = current?.same(initial!) == true && current?.pane?.kind == requested
      print(
        requested.rawValue, name, result, "NSOpenPanelURL", exact,
        "view preserved", unchanged)
      if scrolling {
        let after = current?.pane.flatMap { viewport($0, at: index) }
        let stable = name == "nearby"
        let revealed =
          before?.visible == stable && after?.visible == true
          && (!stable || before?.offset == after?.offset)
        print(requested.rawValue, name, "revealed", revealed)
        if !revealed { ok = false }
      }
      fflush(stdout)
      if result != .verified || !exact || !unchanged {
        if let current, let pane = current.pane {
          print(
            "Readback", current.ok.map(AX.enabled) == true, pane.selection?.count as Any,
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

// Inspect the viewport independently of the code that scrolls it. Selection
// alone is not evidence that the user can see the highlighted file.
private func viewport(_ pane: PickerPane, at index: Int) -> (visible: Bool, offset: CGFloat)? {
  guard let row = pane.items(1, start: index).first,
    let area = AX.one(pane.container, "AXParent"), AX.role(area) == "AXScrollArea",
    let clip = AX.rect(area), let frame = AX.rect(row), !frame.isEmpty
  else { return nil }
  let offset = frame.minY - clip.minY
  let visible = offset >= -1 && frame.maxY <= clip.maxY + 1
  print("Viewport height", clip.height, "item offset", offset, "height", frame.height)
  return (visible, offset)
}
