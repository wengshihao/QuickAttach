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

func capture(_ view: NSView, _ name: String) {
  view.layoutSubtreeIfNeeded()
  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
  view.cacheDisplay(in: view.bounds, to: rep)
  let file = output.appendingPathComponent("\(name)-\(lang).png")
  try! rep.representation(using: .png, properties: [:])!.write(to: file)
  // A toolbar may change language or expose extra actions for a pair of
  // files. Compare the content, not the differently sized hit rectangles.
  let toolbar = view.subviews.compactMap { $0 as? FileActionButton }
  if let first = toolbar.first {
    var trailing: CGFloat?
    var gap: CGFloat?
    for action in toolbar {
      precondition(view.bounds.contains(action.frame))
      precondition(action.frame.midY == first.frame.midY)
      precondition(action.hitTest(CGPoint(x: action.frame.midX, y: action.frame.midY)) === action)
      for child in action.subviews {
        precondition(action.bounds.contains(child.frame))
        precondition(abs(child.frame.midY - action.bounds.midY) < 0.5)
      }
      let start = action.frame.midX - action.contentWidth / 2
      if let trailing {
        let spacing = start - trailing
        precondition(spacing >= 8 && abs(spacing - (gap ?? spacing)) <= 1)
        gap = spacing
      }
      trailing = start + action.contentWidth
    }
  }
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
  let checks = view.subviews.compactMap { $0 as? NSButton }.filter { $0.state == .on }
  precondition(checks.count == 5)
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
    app.canShowSuggestions && app.errors.isEmpty && PickerHost.allCases.allSatisfy(app.follows))
  precondition(first.grants.count == 2 && first.unavailable.isEmpty)
  precondition(first.grants.allSatisfy { $0.resolve() != nil && $0.includesSubfolders })
  precondition(!FirstRun.needed(in: settings))
  capture(view, "first-access")
  app.trusted = true
  setup.refresh()
  capture(view, "first-ready")
  app.trusted = false
  app.grants = []
  app.configure(clear: true)
  for file in files { try FileManager.default.removeItem(at: file) }

  // Test real controls without starting a system permission request.
  let custom = FirstRunPanel(app)
  let buttons = custom.window.contentView!.subviews.compactMap { $0 as? NSButton }
  for title in [L("Desktop"), L("Subfolders"), "Chrome"] {
    buttons.first { $0.title == title }!.performClick(nil)
  }
  let only = custom.choices.prepare {
    precondition($0 == .downloads)
    return dirs[0]
  }
  precondition(only.grants.count == 1 && !only.grants[0].includesSubfolders)
  precondition(only.browsers == [.safari])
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
  precondition(PickerHost.allCases.allSatisfy { !settings.bool(forKey: $0.preference) })
  for key in FirstRun.preferenceKeys {
    settings.removePersistentDomain(forName: domain)
    settings.set(key == "sources" ? Data("[]".utf8) as Any : false, forKey: key)
    precondition(!FirstRun.needed(in: settings))
  }
  print("PASS", lang, "First launch, custom scope, inaccessible folders and preserved settings")
}

func runBench(_ app: App) {
  _ = app.hot.set(-1)
  app.conflict = false
  app.grants = []
  NSApp.appearance = NSAppearance(named: .aqua)
  precondition(L("Settings…") == (zh ? "设置…" : "Settings…"))
  precondition(L("%ld min ago", 6) == (zh ? "6 分钟前" : "6 min ago"))
  precondition(PickerHost.safari.accepts(title: "上传", prompt: true))
  precondition(PickerHost.safari.accepts(title: "Upload", prompt: true))
  precondition(!PickerHost.safari.accepts(title: "Upload", prompt: false))
  precondition(PickerHost.chrome.accepts(title: "Open", prompt: false))
  precondition(PickerHost.chrome.accepts(title: "打开", prompt: false))
  app.render()
  capture(app.glass, "welcome")
  app.drawSettings()
  capture(app.settings.contentView!, "settings")
  app.updates.checkInterface()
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
  let original = app.index.update
  app.index.update = { rows, errors, epoch, session, flag in
    original?(rows, errors, epoch, session, flag)
    guard rows.count == Catalog.recentLimit else { return }
    app.refresh()
    let manual = app.recentScroll!
    precondition(manual.atStart && manual.isShowing(4) && !manual.isShowing(5))
    precondition(manual.rangeLabel.stringValue == "1–5 / 100")
    capture(app.glass, "recent")
    app.say(L("Check the clipboard and paste access."))
    precondition(manual.rangeLabel.isHidden)
    capture(app.glass, "recent-warning")
    checkWheel(manual)
    precondition(manual.rangeLabel.isHidden)
    let size = app.panel.frame.size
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
    app.refresh()
    precondition(app.recentScroll!.atStart)
    let screen = NSScreen.screens[0]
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
      if width == 1440 {
        let surface = scroll.superview!
        surface.appearance = NSAppearance(named: .darkAqua)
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
      app.latest = [rows.last!] + rows.dropLast()
      precondition(app.attachment.recheckFixture(interacting: true)[24] == pinned)
      let refreshed = app.attachment.recheckFixture(interacting: false)
      let latest = app.attachment.previewScroll!
      precondition(refreshed[25] == pinned && latest.isShowing(25))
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
    precondition(single.frame.width == 180 && single.frame.height == 132)
    app.attachment.showFixture(on: screen, host: .chrome, layout: single, name: "chrome-single")
    precondition(app.attachment.previewScroll!.rangeLabel.isHidden)
    app.attachment.hide()
    app.settings.close()
    print("PASS", lang, "AppKit, background Settings, Chrome laptop layouts and picker prompts")
    app.quit()
  }
  app.configure()
  DispatchQueue.main.asyncAfter(deadline: .now() + 9) { exit(3) }
}
