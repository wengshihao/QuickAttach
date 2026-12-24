import AppKit
import Shared

// Test-only process, isolated preferences, temporary source data and offscreen
// AppKit views. No Accessibility access or actions on browser windows.
private let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
private let lang = CommandLine.arguments[2]
private let zh = lang == "zh-Hans"

// Exercise AppKit's responder chain locally, without posting system input.
private func checkWheel(_ scroll: FileScrollView) {
  let wheel = CGEvent(
    scrollWheelEvent2Source: nil, units: .line,
    wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0)!
  // AppKit maps a Shift-modified wheel to the horizontal axis.
  wheel.flags = []
  let event = NSEvent(cgEvent: wheel)!
  let start = scroll.position
  let delta = event.scrollingDeltaY
  scroll.items[0]!.scrollWheel(with: event)
  let moved = scroll.position - start
  precondition(moved > 0 && abs(moved + delta) < 0.01, "Wheel moved \(moved) for delta \(delta)")
  scroll.move(to: 0)
}

// Keep the pointer fixed while moving the clip view. No synthetic exits
// are delivered to old rows, even after they return to the viewport.
private func checkHover(_ scroll: FileScrollView) {
  let row = scroll.items[0]!
  let point = scroll.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), from: row)
  scroll.testPointer = point
  for index in [0, 14, 15, 16, 17, 14, 1, 0] {
    scroll.move(to: CGFloat(index))
    let active = scroll.items.filter {
      ($0.value as? Row)?.isHovered == true || ($0.value as? SelectButton)?.isHovered == true
    }
    precondition(active.count == 1 && active[index] != nil, "hover \(index) \(active.keys)")
  }
  scroll.testPointer = NSPoint(x: -1, y: -1)
  scroll.move(to: 0)
  precondition(scroll.hoveredItem == nil)
  scroll.testPointer = nil
}

func capture(_ view: NSView, _ name: String) {
  view.layoutSubtreeIfNeeded()
  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
  view.cacheDisplay(in: view.bounds, to: rep)
  let file = output.appendingPathComponent("\(name)-\(lang).png")
  try! rep.representation(using: .png, properties: [:])!.write(to: file)
  func inspect(_ v: NSView) {
    if let text = v as? NSTextField, !text.stringValue.isEmpty {
      let w = text.intrinsicContentSize.width
      // AppKit uses zero for an unrestricted wrapping label.
      if text.maximumNumberOfLines != 1, let cell = text.cell {
        let size = cell.cellSize(forBounds: text.bounds)
        precondition(size.height <= text.bounds.height + 2)
      } else if w > text.bounds.width + 2 && !text.stringValue.hasPrefix("/") {
        print("Check text width", name, Int(w), Int(text.bounds.width), text.stringValue.prefix(35))
      }
    }
    for child in v.subviews { inspect(child) }
  }
  inspect(view)
}

private func checkFirstRun(_ app: App, dirs: [URL]) throws {
  let domain = previewDomain
  let settings = defaults
  defer { settings.removePersistentDomain(forName: domain) }
  precondition(FirstRun.needed(in: settings))
  let setup = FirstRunPanel(app) { dirs[$0.rawValue] }
  app.firstRun = setup
  let view = setup.window.contentView!
  capture(view, "first-run")
  view.appearance = NSAppearance(named: .darkAqua)
  capture(view, "first-run-dark")
  view.appearance = nil
  let checks = view.subviews.compactMap { $0 as? NSButton }.filter { !($0 is NSPopUpButton) && $0.state == .on }
  precondition(checks.count == 3)
  let scope = view.subviews.compactMap { $0 as? NSPopUpButton }.first!
  precondition(PickerScope(selection: scope) == .allApps && setup.choices.scope == .allApps)
  precondition(!setup.choices.folders.contains(.documents))
  // Press the actual default action and wait for the same catalog that
  // powers both browser suggestions and the manual panel.
  let nested = dirs[1].appendingPathComponent("sub", isDirectory: true)
  try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
  let files = [
    dirs[0].appendingPathComponent("Fresh.pdf"), nested.appendingPathComponent("Nested.xlsx"),
  ]
  for file in files { try Data([1]).write(to: file) }
  let start = view.subviews.compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "\r" }!
  start.performClick(nil)
  let deadline = Date().addingTimeInterval(3)
  while app.latest.count != 2 && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
  }
  let first = setup.result!
  precondition(Set(app.latest.map { $0.file.name }) == Set(files.map(\.lastPathComponent)))
  precondition(
    app.canShowSuggestions && app.errors.isEmpty && app.pickerScope == .allApps)
  precondition(first.grants.count == 2 && first.unavailable.isEmpty)
  precondition(first.grants.allSatisfy { $0.resolve() != nil && $0.includesSubfolders })
  precondition(!FirstRun.needed(in: settings))
  capture(view, "first-access")
  app.trusted = true
  setup.refresh()
  capture(view, "first-ready")
  let ready = view.subviews.compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "\r" }!
  precondition(ready.title == L("Done"))
  // The first upload itself can finish setup, without pressing Done.
  // Clear History must leave the catalog empty until a real request for
  // suggestions, then resume watching without opening Suggested Files.
  app.configure(clear: true)
  precondition(app.cleared && app.latest.isEmpty && !app.preparingFiles && app.canShowSuggestions)
  app.attachment.showFixture(on: NSScreen.screens[0], host: .chrome, name: "resume-browser")
  precondition(app.firstRun == nil && !app.panel.isVisible)
  precondition(!app.cleared && app.preparingFiles)
  let resumed = Date().addingTimeInterval(3)
  while app.latest.count != 2 && Date() < resumed {
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
  }
  precondition(
    Set(app.attachment.recheckFixture(interacting: false).map(\.name))
      == Set(files.map(\.lastPathComponent)))
  app.attachment.hide()
  print("PASS", lang, "Automatic first upload and indexing after clearing history")
  let optedIn = FirstRunPanel(app)
  let documents = optedIn.window.contentView!.subviews.compactMap { $0 as? NSButton }
    .first { $0.title == L("Documents") }!
  documents.performClick(nil)
  precondition(optedIn.choices.prepare { dirs[$0.rawValue] }.grants.count == 3)
  app.trusted = false
  app.grants = []
  app.configure(clear: true)
  for file in files { try FileManager.default.removeItem(at: file) }

  // Test real controls without starting a system permission request.
  let custom = FirstRunPanel(app)
  let buttons = custom.window.contentView!.subviews.compactMap { $0 as? NSButton }
  for title in [L("Desktop"), L("Subfolders")] {
    buttons.first { $0.title == title }!.performClick(nil)
  }
  let menu = buttons.compactMap { $0 as? NSPopUpButton }.first!
  for mode in [PickerScope.off, .browsers] {
    menu.selectItem(withTitle: mode.title)
    precondition(menu.sendAction(menu.action, to: menu.target))
    precondition(custom.choices.scope == mode)
  }
  let only = custom.choices.prepare {
    precondition($0 == .downloads)
    return dirs[0]
  }
  precondition(only.grants.count == 1 && !only.grants[0].includesSubfolders)
  precondition(only.scope == .browsers)
  let partial = FirstRun().prepare {
    $0 == .desktop ? dirs[0].appendingPathComponent("missing") : dirs[0]
  }
  precondition(partial.grants.count == 1 && partial.unavailable == [.desktop])
  setup.refresh(partial)
  capture(view, "first-partial")
  let none = FirstRun().prepare { _ in nil }
  precondition(none.grants.isEmpty && none.unavailable.count == 2)
  setup.refresh(none)
  capture(view, "first-unavailable")
  setup.close()
  app.firstRun = custom
  custom.close()
  precondition(!FirstRun.needed(in: settings))
  precondition(PickerScope.load(settings) == .off)
  for (safari, chrome, expected) in [
    (true, true, PickerScope.browsers), (true, false, .safariOnly),
    (false, true, .chromeOnly), (false, false, .off),
  ] {
    settings.removePersistentDomain(forName: domain)
    settings.set(safari, forKey: "safariAssist")
    settings.set(chrome, forKey: "chromeAssist")
    precondition(PickerScope.load(settings) == expected && !expected.includes(.application))
    precondition(expected.includes(.safari) == safari && expected.includes(.chrome) == chrome)
  }
  precondition(PickerScope.allApps.includes(.application))
  precondition(PickerScope.allApps.host(NSRunningApplication.current) == nil)
  for key in FirstRun.preferenceKeys {
    settings.removePersistentDomain(forName: domain)
    settings.set(key == "sources" ? Data("[]".utf8) as Any : false, forKey: key)
    precondition(!FirstRun.needed(in: settings))
  }
  print("PASS", lang, "First launch, custom scope, inaccessible folders and preserved settings")
}

private func keystroke(
  _ code: UInt16, _ text: String = "", flags: NSEvent.ModifierFlags = [], repeating: Bool = false
) -> NSEvent {
  NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: flags,
    timestamp: 0, windowNumber: 0, context: nil, characters: text,
    charactersIgnoringModifiers: text,
    isARepeat: repeating, keyCode: code)!
}

private func checkBindings(_ app: App) {
  precondition(
    FileCommand.allCases.allSatisfy {
      app.bindings.enabled($0) == $0.enabledByDefault && app.bindings.shortcut($0) == $0.standard
    })
  for (code, text) in [(UInt16(8), "c"), (UInt16(9), "v")] {
    let key = FileShortcut(text, .command)
    precondition(!key.allowed && app.bindings.action(for: key) == nil)
    precondition(!app.key(keystroke(code, text, flags: .command)))
    precondition(!app.key(keystroke(code, text, flags: .command, repeating: true)))
    precondition(!app.bindings.set(.preview, shortcut: key, enabled: true))
  }
  let legacy = ["copyPath": ["shortcut": ["key":"c","flags":NSEvent.ModifierFlags.command.rawValue], "enabled":true]]
  defaults.set(try! JSONSerialization.data(withJSONObject: legacy), forKey: FileBindings.preference)
  let migrated = FileBindings()
  precondition(!migrated.enabled(.copyPath) && migrated.action(for: FileShortcut("c", .command)) == nil)
  app.bindings.reset()
  app.shortcutPage = true
  app.drawSettings()
  let section = app.settings.contentView!
  capture(section, "shortcuts")
  section.appearance = NSAppearance(named: .darkAqua)
  capture(section, "shortcuts-dark")
  func controls() -> [NSButton] {
    app.settings.contentView!.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
  }
  let check = controls().first { $0.title == L("Preview") }!
  check.performClick(nil)
  precondition(!app.bindings.enabled(.preview) && !FileBindings().enabled(.preview))
  precondition(!app.key(keystroke(49, " ")))
  controls().first { $0.title == L("Preview") }!.performClick(nil)
  controls().first { $0.title == L("Space") }!.performClick(nil)
  precondition(app.recording == .preview)
  precondition(app.captureShortcut(keystroke(36)) && app.shortcutNotice != nil)
  precondition(
    app.captureShortcut(keystroke(13, "w", flags: .command)) && app.shortcutNotice != nil)
  precondition(app.captureShortcut(keystroke(35, "p", flags: .command)))
  precondition(
    app.recording == nil && FileBindings().action(for: FileShortcut("p", .command)) == .preview)
  precondition(app.bindings.action(for: keystroke(49)) == nil)
  precondition(app.bindings.action(for: keystroke(35, "p", flags: [.command, .shift])) == nil)
  precondition(app.bindings.action(for: keystroke(76)) == .finder)
  app.recording = .finder
  precondition(app.captureShortcut(keystroke(53)))
  precondition(app.bindings.shortcut(.finder) == FileCommand.finder.standard)
  app.shortcutPage = false
  app.bindings.reset()
  app.drawSettings()
  print(
    "PASS", lang, "Local shortcut controls, reassignment, conflicts, cancellation and persistence")
}

// Actual Quick Look view, isolated files and a local key event. No system
// keystrokes, Finder access or browser permissions are required.
private func checkPreviewSaves(_ app: App, dir: URL) throws {
  let url = dir.appendingPathComponent("Preview-\(lang).txt")
  try Data("before".utf8).write(to: url)
  let folder = Grant(dir)!
  app.grants = [folder]
  let source = folder.resolve()!
  let before = File(source: source, url: url)!
  app.previewFile(before)
  let preview = app.preview!
  let content = preview.contentView!.subviews.first!
  func waitFor(_ condition: () -> Bool) {
    let end = Date().addingTimeInterval(2)
    while !condition() && Date() < end {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(condition() && app.preview === preview)
  }
  let repeatKey = keystroke(49, " ", repeating: true)
  precondition(preview.keyHandler?(repeatKey) == true && app.preview === preview)
  try Data("same item, new content".utf8).write(to: url)
  let after = File(source: source, url: url)!
  precondition(before.id == after.id && before.stamp != after.stamp)
  app.index.update?([], [], app.epoch, app.session, false)
  waitFor { app.quickLook?.file == after }
  precondition(preview.contentView?.subviews.first === content)
  try Data("replacement".utf8).write(to: url, options: .atomic)
  let replacement = File(source: source, url: url)!
  precondition(after.id != replacement.id)
  app.index.update?([], [], app.epoch, app.session, false)
  func loadButton() -> NSButton? {
    preview.contentView!.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }.first
  }
  waitFor { loadButton() != nil }
  precondition(app.quickLook?.file == after)
  loadButton()!.performClick(nil)
  precondition(app.quickLook?.file == replacement && app.preview === preview)
  try FileManager.default.removeItem(at: url)
  app.index.update?([], [], app.epoch, app.session, false)
  waitFor { preview.contentView?.subviews.first is NSStackView }
  precondition(loadButton() == nil)
  precondition(preview.keyHandler?(keystroke(49, " ")) == true && app.preview == nil)
  app.grants = []
  print("PASS", lang, "Space repeat, in-place save, replacement, removal and explicit close")
}

// Verify the native drag payload on a private pasteboard. Never grant
// the test app permissions or write to the user's general clipboard.
private func checkAccessGuide() {
  let screen = CGRect(x: 0, y: 40, width: 1512, height: 910)
  let left = screen.offsetBy(dx: -1512, dy: 120)
  func guide(_ settings: CGRect) -> GuidePlacement? {
    GuidePlacement.place(settings: settings, primaryHeight: 982, screens: [screen, left])
  }
  let centered = CGRect(x: 380, y: 180, width: 740, height: 625)
  let below = guide(centered)!
  precondition(below.frame.maxY + 10 == 982 - centered.maxY && below.arrow == "arrow.up")
  let above = guide(centered.offsetBy(dx: 0, dy: 130))!
  precondition(above.arrow == "arrow.down" && screen.contains(above.frame))
  let secondary = guide(centered.offsetBy(dx: -1512, dy: -120))!
  precondition(left.contains(secondary.frame) && secondary.arrow == below.arrow)
  let maximized = guide(CGRect(x: 0, y: 32, width: 1512, height: 910))!
  precondition(screen.contains(maximized.frame) && maximized.frame.minY >= screen.minY + 60)
  precondition(guide(centered.offsetBy(dx: 4000, dy: 0)) == nil)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let window = NSPanel(contentRect: below.frame, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
  for restoring in [false, true] {
    let strip = AccessStrip(restoring: restoring)
    window.contentView = strip
    let icon = CGPoint(x: 34, y: 36)
    precondition(strip.hitTest(icon) === strip)
    precondition(strip.hitTest(CGPoint(x: 130, y: 47)) === strip)
    precondition(strip.hitTest(CGPoint(x: 392, y: 36)) is NSButton)
    let item = strip.dragItem(at: icon)!
    precondition(item.draggingFrame.contains(icon))
    board.clearContents()
    precondition(board.writeObjects([item.item as! NSPasteboardWriting]))
    precondition(board.pasteboardItems?.count == 1)
    let url = URL(string: board.string(forType: .fileURL)!)!
    precondition(url.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path)
    let title = restoring ? "access-guide-restore" : "access-guide"
    capture(strip, title)
    strip.appearance = NSAppearance(named: .darkAqua)
    capture(strip, title + "-dark")
    var closed = false
    strip.onClose = { closed = true }
    strip.subviews.compactMap { $0 as? NSButton }.first!.performClick(nil)
    precondition(closed)
  }
  print("PASS", lang, "Access guide, screen edges, app URL, full drag area and close")
}

func runBench(_ app: App) {
  _ = app.hot.set(-1)
  app.conflict = false
  app.grants = []
  NSApp.appearance = NSAppearance(named: .aqua)
  checkAccessGuide()
  precondition(L("Settings…") == (zh ? "设置…" : "Settings…"))
  precondition(L("%ld min ago", 6) == (zh ? "6 分钟前" : "6 min ago"))
  for role in ["AXSheet", "AXWindow", "AXDialog"] {
    precondition(PickerHost.surface(identifier: "open-panel", role: role, in: .application) == .application)
    precondition(PickerHost.surface(identifier: "save-panel", role: role, in: .application) == .save)
  }
  precondition(PickerHost.surface(identifier: "FinderWindow", role: "AXWindow", in: .finder) == .finder)
  precondition(PickerHost.surface(identifier: "FinderWindow", role: "AXWindow", in: .application) == nil)
  precondition(PickerHost.surface(identifier: "open-panel", role: "AXWebArea", in: .application) == nil)
  precondition(PickerHost.surface(identifier: "Desktop", role: "AXWindow", in: .finder) == nil)
  precondition(PickerHost.application.selectsFiles && PickerHost.chrome.selectsFiles)
  precondition(PickerHost.safari.selectsFiles && !PickerHost.save.selectsFiles)
  precondition(!PickerHost.finder.selectsFiles)
  precondition(!PickerScope.browsers.includes(.finder) && !PickerScope.browsers.includes(.save))
  precondition(PickerScope.allApps.includes(.finder))
  precondition(!PickerHost.canAttach(confirmEnabled: true, alreadyAttached: false))
  precondition(PickerHost.safari.accepts(title: "上传", prompt: true))
  precondition(PickerHost.safari.accepts(title: "Upload", prompt: true))
  precondition(!PickerHost.safari.accepts(title: "Upload", prompt: false))
  precondition(PickerHost.chrome.accepts(title: "Open", prompt: false))
  precondition(PickerHost.chrome.accepts(title: "打开", prompt: false))
  app.render()
  capture(app.glass, "welcome")
  app.drawSettings()
  let settingsButtons = app.settings.contentView!.subviews.flatMap { [$0] + $0.subviews }
    .compactMap { $0 as? NSButton }
  precondition(settingsButtons.contains { $0.title == L("Automatically check for updates") })
  precondition(settingsButtons.contains { $0.title == L("Suggested Files") })
  capture(app.settings.contentView!, "settings")
  app.updates.checkInterface(language: lang)
  let names =
    zh
    ? ["提案.pdf", "提案.pdf", "首页设计.png", "项目预算.xlsx", "会议纪要.docx"]
    : ["Proposal.pdf", "Proposal.pdf", "Homepage.png", "Budget.xlsx", "Meeting notes.docx"]
  let sources = zh ? ["导出", "下载", "桌面"] : ["Exports", "Downloads", "Desktop"]
  let dirs = sources.map { output.appendingPathComponent($0, isDirectory: true) }
  for dir in dirs {
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  try! checkFirstRun(app, dirs: dirs)
  checkBindings(app)
  try! checkPreviewSaves(app, dir: dirs[0])
  let fm = FileManager.default
  for (i, name) in names.enumerated() {
    let path = dirs[[0, 1, 2, 1, 2][i]].appendingPathComponent(name).path
    precondition(
      fm.createFile(
        atPath: path,
        contents: Data(repeating: 65, count: [1_530_200, 1_431_250, 816300, 75000, 98400][i])))
    try! fm.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-Double([12, 180, 720, 1260, 7200][i]))],
      ofItemAtPath: path)
  }
  for i in 0..<105 {
    let file = dirs[i % 3].appendingPathComponent((zh ? "历史附件" : "Attachment") + "-\(i).txt")
    try! Data([UInt8(i)]).write(to: file)
    try! fm.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: Double(i + 1))], ofItemAtPath: file.path)
  }
  app.grants = dirs.map { Grant($0)! }
  app.grants[1].includesSubfolders = false
  app.drawSettings()
  capture(app.settings.contentView!, "folder-settings")
  func checkAccess(_ expected: SuggestionAccess, _ screenshot: String) {
    app.drawSettings()
    let root = app.settings.contentView!
    let controls = root.subviews.flatMap { $0.subviews }
    let actions = controls.compactMap { $0 as? NSButton }
    let text = controls.compactMap { $0 as? NSTextField }
    precondition(app.suggestionAccess == expected)
    let menu = actions.compactMap { $0 as? NSPopUpButton }.first!
    precondition(PickerScope(selection: menu) == app.pickerScope)
    precondition(text.contains { $0.stringValue == L("Automatic suggestions") })
    precondition(actions.contains { $0.title == L("System Settings…") } == expected.needsPermission)
    capture(root, screenshot)
  }
  precondition(app.suggestionAccess == .off)
  func chooseScope(_ scope: PickerScope) {
    let menu = app.settings.contentView!.subviews.flatMap { $0.subviews }
      .compactMap { $0 as? NSPopUpButton }.first!
    menu.selectItem(withTitle: scope.title)
    precondition(menu.sendAction(menu.action, to: menu.target))
    precondition(app.pickerScope == scope)
  }
  for mode in [PickerScope.safariOnly, .chromeOnly, .browsers, .off, .allApps] {
    chooseScope(mode)
  }
  checkAccess(.pending, "settings-request")
  defaults.set(true, forKey: "hadBrowserAccess")
  checkAccess(.restore, "settings-restore")
  app.trusted = true
  checkAccess(.active, "settings-active")
  // Render the guide from the real Settings view with portable example paths.
  // Never include a machine's temporary directory in a published screenshot.
  let examples = ["~/Projects/Exports", "~/Downloads", "~/Desktop"]
  var shown = Set<String>()
  func useExamplePaths(_ view: NSView) {
    if let label = view as? NSTextField, label.stringValue.hasPrefix("/"),
      let index = dirs.firstIndex(where: { $0.path == label.stringValue })
    {
      label.stringValue = examples[index]
      shown.insert(label.stringValue)
    }
    for child in view.subviews { useExamplePaths(child) }
  }
  let settings = app.settings.contentView!
  useExamplePaths(settings)
  precondition(shown == Set(examples))
  capture(settings, "settings-guide")
  app.trusted = false
  precondition(app.suggestionAccess == .restore)
  defaults.removeObject(forKey: "hadBrowserAccess")
  chooseScope(.off)
  for key in PickerScope.keys { defaults.removeObject(forKey: key) }
  app.drawSettings()
  print("PASS", lang, "Picker scope, migration, pending, reauthorize, active, revoked")
  let original = app.index.update
  app.index.update = { rows, errors, epoch, session, flag in
    original?(rows, errors, epoch, session, flag)
    guard rows.count == Catalog.recentLimit else { return }
    app.refresh()
    var manual = app.recentScroll!
    precondition(
      manual.verticalScroller is FileScroller && FileScroller.isCompatibleWithOverlayScrollers)
    precondition(manual.atStart && manual.isShowing(4) && !manual.isShowing(5))
    precondition(manual.rangeLabel.stringValue == "1–5 / 100")
    precondition(app.glass.subviews.compactMap { $0 as? NSTextField }.contains {
      $0.stringValue == L("Suggested Files")
    })
    capture(app.glass, "recent")
    defaults.set(true, forKey: "chromeAssist")
    app.render()
    let pendingButtons = app.glass.subviews.compactMap { $0 as? NSButton }
    precondition(pendingButtons.contains { $0.title == L("Allow Access…") })
    precondition(app.glass.subviews.compactMap { $0 as? NSTextField }.contains {
      $0.stringValue == L("Suggested Files")
    })
    capture(app.glass, "access-pending")
    defaults.removeObject(forKey: "chromeAssist")
    app.refresh()
    manual = app.recentScroll!
    app.say(L("No image on the clipboard"))
    precondition(manual.rangeLabel.isHidden)
    capture(app.glass, "recent-warning")
    checkWheel(manual)
    checkHover(manual)
    print("PASS", lang, "One hovered item during scrolling, standard editing keys reserved")
    precondition(manual.rangeLabel.isHidden)
    let size = app.panel.frame.size
    precondition(size.height == 380 && manual.frame.maxY == size.height - 12)
    let headerButtons = app.glass.subviews.compactMap { $0 as? NSButton }
    precondition(headerButtons.count == 3 && headerButtons.allSatisfy { abs($0.frame.midY - 26) < 1 })
    manual.move(to: 35)
    let file = (manual.items[37] as! Row)
    precondition(file.item.file == rows[37].file && file.accessibilityPerformPress())
    precondition(app.selectedFile == rows[37].file && app.recentScroll!.isShowing(37))
    precondition(app.recentScroll!.position == 35)
    precondition(!app.recentScroll!.rangeLabel.isHidden)
    func key(_ code: UInt16, _ text: String = "") {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: 0, context: nil, characters: text,
        charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code)!
      precondition(app.key(event))
    }
    key(125)
    precondition(app.selectedFile == rows[38].file)
    key(121)
    precondition(app.selectedFile == rows[43].file && app.recentScroll!.position == 40)
    key(18, "1")
    precondition(app.selectedFile == rows[40].file)
    key(49)
    precondition(app.preview?.title == rows[40].file.name && app.previewedSuggestion == nil)
    app.closePreview()
    precondition(app.preview == nil)
    key(119)
    precondition(app.recentScroll!.atEnd && app.recentScroll!.isShowing(rows.count - 1))
    precondition(app.panel.frame.size == size && app.selectedFile == rows.last!.file)
    capture(app.glass, "recent-end")
    app.select(0)
    capture(app.glass, "recent-pair")
    app.select(3)
    capture(app.glass, "recent-selected")
    app.glass.appearance = NSAppearance(named: .darkAqua)
    capture(app.glass, "recent-dark")
    app.glass.appearance = nil
    app.refresh()
    precondition(app.recentScroll!.atStart)
    let screen = NSScreen.screens[0]
    // A background manual panel must not suppress the browser. While a drag
    // is in progress it must never be dismissed or steal the drop.
    app.panel.alphaValue = 0
    app.panel.ignoresMouseEvents = true
    app.panel.orderBack(nil)
    let selectedIndex = 41
    app.select(selectedIndex)
    let selectedFile = rows[selectedIndex].file
    let position = app.recentScroll!.position
    var revealedFiles = [URL]()
    app.testReveal = { revealedFiles.append($0) }
    key(36)
    precondition(app.key(keystroke(36, repeating: true)))
    precondition(revealedFiles == [selectedFile.url] && app.panel.isVisible && !app.canFollowFinder)
    precondition(app.selectedFile == selectedFile && app.recentScroll!.position == position)
    let actions = (app.recentScroll!.items[selectedIndex] as! Row).actions!()!
    for command in [FileCommand.paste, .copyPath] {
      precondition(actions.items.contains { $0.title == command.title && $0.keyEquivalent.isEmpty })
    }
    actions.performActionForItem(at: 1)
    precondition(revealedFiles == [selectedFile.url, selectedFile.url] && app.panel.isVisible)
    app.testReveal = nil
    precondition(app.bindings.set(.preview, shortcut: FileShortcut("p", .command), enabled: true))
    precondition(!app.key(keystroke(49)) && app.preview == nil)
    let commandP = keystroke(35, "p", flags: .command)
    precondition(app.key(commandP) && app.preview != nil)
    precondition(app.preview?.keyHandler?(commandP) == true && app.preview == nil)
    app.bindings.reset()
    print(
      "PASS", lang, "Finder keeps manual panel and selection, menu actions and remapped preview")
    app.dragging = true
    precondition(app.panel.isVisible && !app.canShowSuggestions)
    app.dragging = false
    app.previewFile(rows[0].file)
    precondition(app.preview != nil && app.canShowSuggestions)
    app.latest = []
    app.attachment.showFixture(on: screen, host: .chrome, name: "empty-browser")
    precondition(!app.panel.isVisible && app.preview == nil)
    app.latest = rows
    precondition(app.attachment.recheckFixture(interacting: true) == rows.map(\.file))
    app.attachment.hide()
    app.panel.alphaValue = 1
    app.panel.ignoresMouseEvents = false
    print(
      "PASS", lang,
      "Chrome after onboarding, manual window handoff, empty to populated, drag safety")
    app.attachment.showFixture(on: screen)
    app.attachment.hide()

    // Reproduce switching back to Chrome after enabling suggestions without
    // closing Settings. The test window remains transparent and noninteractive.
    app.settings.alphaValue = 0
    app.settings.ignoresMouseEvents = true
    app.settings.orderBack(nil)
    precondition(app.hasSettings && app.canShowSuggestions)
    for (width, height, pickerWidth) in [(1280, 800, 880), (1440, 900, 880), (1280, 800, 1000)] {
      let display = CGRect(x: 0, y: 0, width: width, height: height)
      let visible = CGRect(x: 0, y: 64, width: width, height: height - 100)
      let sheet = CGRect(
        x: visible.midX - CGFloat(pickerWidth) / 2, y: visible.midY - 224,
        width: CGFloat(pickerWidth), height: 448)
      let ax = sheet.offsetBy(dx: 0, dy: display.height - 2 * sheet.midY)
      let layout = Placement.suggestions(
        of: ax, primaryHeight: display.height, visible: [visible], count: rows.count)!
      precondition(visible.contains(layout.frame) && !layout.frame.intersects(sheet))
      if pickerWidth == 880 {
        precondition(!layout.horizontal && layout.frame.minX == sheet.maxX + 10)
      } else {
        precondition(layout.horizontal && layout.frame.maxY == sheet.minY - 10)
      }
      app.attachment.showFixture(
        on: screen, host: .chrome, layout: layout, name: "chrome-\(width)-\(pickerWidth)")
      let scroll = app.attachment.previewScroll!
      precondition(scroll.hasVerticalScroller == !layout.horizontal)
      if width == 1440 {
        let surface = scroll.superview!
        let style = scroll.scrollerStyle
        func useStyle(_ next: NSScroller.Style) {
          scroll.scrollerStyle = next
          scroll.arrange(
            frame: scroll.frame, count: rows.count, horizontal: false, rowHeight: 50, gap: 6)
          scroll.layoutSubtreeIfNeeded()
          precondition(scroll.verticalScroller is FileScroller)
        }
        useStyle(.legacy)
        scroll.move(to: 12)
        let bar = scroll.verticalScroller!
        let knob = bar.rect(for: .knob)
        precondition(!knob.isEmpty && knob.width >= 8)
        scroll.move(to: 0)
        capture(surface, "scroll-light")
        surface.appearance = NSAppearance(named: .darkAqua)
        capture(surface, "scroll-dark")
        useStyle(style)
        scroll.move(to: 0)
        capture(surface, "dark")
        surface.effectiveAppearance.performAsCurrentDrawingAppearance {
          let ink = scroll.rangeLabel.textColor!.usingColorSpace(.sRGB)!
          precondition(ink.brightnessComponent > 0.6, "Range must follow Dark Mode")
        }
        surface.appearance = nil
        scroll.reveal(scroll.count - 1)
        capture(surface, "chrome-end")
        scroll.move(to: 0)
      }
      checkWheel(scroll)
      checkHover(scroll)
      scroll.move(to: 24)
      let pinned = rows[24].file
      let button = scroll.items[24] as! SelectButton
      let click = NSEvent.mouseEvent(
        with: .rightMouseDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      let menu = button.menu(for: click)!
      precondition(menu.items.map(\.title) == [L("Preview"), L("Show in Finder")])
      var revealed: URL?
      app.testReveal = { revealed = $0 }
      if width == 1440 {
        menu.performActionForItem(at: 0)
        precondition(
          app.previewedSuggestion == pinned
            && app.preview?.styleMask.contains(.nonactivatingPanel) == true)
        precondition(button.feedback == .idle && revealed == nil)
        app.closePreview()
        precondition(app.preview == nil && app.previewedSuggestion == nil)
        menu.performActionForItem(at: 1)
        precondition(revealed == pinned.url && button.feedback == .idle)
        revealed = nil
      }
      app.attachment.confirmFixture(button)
      app.latest = [rows.last!] + rows.dropLast()
      precondition(app.attachment.recheckFixture(interacting: true)[24] == pinned)
      let refreshed = app.attachment.recheckFixture(interacting: false)
      let latest = app.attachment.previewScroll!
      precondition(refreshed[25] == pinned && latest.isShowing(25))
      precondition((latest.items[25] as? SelectButton)?.feedback == .verified)
      precondition((latest.items[24] as? SelectButton)?.feedback != .verified)
      precondition(latest.items[25]?.toolTip?.hasPrefix(pinned.url.path + "\n") == true)
      menu.performActionForItem(at: 1)
      precondition(revealed == nil, "Stale menu must not reveal a replacement file")
      app.testReveal = nil
      app.latest = rows
      app.attachment.hide()
    }
    // Full-height sheet on a short screen. The lower action area extends
    // unusually high. Even the swapped panel must stay clear of both buttons.
    let short = CGRect(x: 0, y: 0, width: 1024, height: 440)
    let buttons = [740, 880].map { CGRect(x: $0, y: 300, width: 118, height: 36) }
    let overlay = Placement.suggestions(
      of: short, primaryHeight: short.height, visible: [short], count: rows.count,
      actionButtons: buttons)!
    for frame in [overlay.frame, overlay.alternate!] {
      precondition(short.contains(frame) && frame.minY >= short.height - 300 + 10)
      precondition(frame.height < CGFloat(rows.count) * Placement.rowStep)
    }
    app.attachment.showFixture(
      on: screen, host: .chrome, layout: overlay, name: "chrome-overlay")
    app.attachment.hide()
    // With just one file there's no scroll range. The same header still
    // needs room for a wrapped suggestion or an action the user must take.
    app.latest = [rows[0]]
    let single = Placement.suggestions(
      of: CGRect(x: 190, y: 80, width: 900, height: 560), primaryHeight: 800,
      visible: [CGRect(x: 0, y: 30, width: 1280, height: 740)], count: 1)!
    precondition(single.frame.width == 180 && single.frame.height == 100)
    app.attachment.showFixture(on: screen, host: .chrome, layout: single, name: "chrome-single")
    precondition(app.attachment.previewScroll!.rangeLabel.isHidden)
    app.attachment.rejectFixture(rows[0].file)
    precondition(app.attachment.recheckFixture(interacting: false).isEmpty)
    precondition(app.latest.map(\.file) == [rows[0].file])
    app.attachment.hide()
    app.attachment.showFixture(on: screen, host: .chrome, layout: single, name: "fresh-sheet")
    precondition(app.attachment.recheckFixture(interacting: false) == [rows[0].file])
    app.attachment.hide()
    app.settings.close()
    print("PASS", lang, "AppKit, background Settings, Chrome laptop layouts and picker prompts")
    app.quit()
  }
  app.configure()
  DispatchQueue.main.asyncAfter(deadline: .now() + 9) { exit(3) }
}
