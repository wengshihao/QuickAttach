import AppKit
import ApplicationServices
import QuickLookUI
import Shared

let defaults = UserDefaults.standard
let width: CGFloat = 410
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
  var status: NSStatusItem!
  var hot: HotKey!
  var conflict = false, cleared = false, dragging = false
  let panel = Palette(
    contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
  let glass = Glass()
  let index = Index()
  lazy var attachment = Attachment(self)
  func follows(_ host: PickerHost) -> Bool {
    #if QA_PILOT
      return host == .safari
    #else
      return defaults.bool(forKey: host.preference)
    #endif
  }
  var assistEnabled: Bool { PickerHost.allCases.contains(where: follows) }
  var accessTimer: Timer?
  var trusted = false
  var diagnostics: Bool {
    #if QA_PILOT
      return true
    #else
      return CommandLine.arguments.contains("--picker-diagnostics")
    #endif
  }
  func logPicker(_ code: String) {
    if diagnostics {
      print("QuickAttach", code)
      fflush(stdout)
    }
  }
  func updateAccess() {
    #if !QA_PILOT && !QA_SMOKE && !QA_BENCH && !QA_DRAG
      let allowed = assistEnabled && AXIsProcessTrusted()
      if allowed != trusted {
        trusted = allowed
        logPicker(allowed ? "assist-on" : "assist-off")
        if allowed { attachment.start() } else { attachment.stop() }
        if hasSettings { drawSettings() }
      }
      if !assistEnabled {
        accessTimer?.invalidate()
        accessTimer = nil
      } else if accessTimer == nil {
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
          self?.updateAccess()
        }
        timer.tolerance = 0.5
        accessTimer = timer
      }
    #endif
  }
  private var settingsWindow: NSWindow?
  var hasSettings: Bool { settingsWindow?.isVisible == true }
  var settings: NSWindow {
    if let settingsWindow { return settingsWindow }
    let settings = Palette(
      contentRect: NSRect(x: 0, y: 0, width: 564, height: 628),
      styleMask: [.borderless], backing: .buffered, defer: true)
    settings.backgroundColor = .clear
    settings.isOpaque = false
    settings.hasShadow = true
    settings.hidesOnDeactivate = false
    settings.keyHandler = { [weak settings, weak self] event in
      if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "q" {
        self?.quit()
        return true
      }
      guard let settings, settings.attachedSheet == nil,
        event.keyCode == 53
          || (event.modifierFlags.contains(.command)
            && event.charactersIgnoringModifiers == "w")
      else { return false }
      settings.close()
      return true
    }
    // Keep the drawing space consistent with the accessory panels even when
    // this window opens on a wide-gamut display.
    settings.colorSpace = .sRGB
    settings.title = L("QuickAttach Settings")
    settings.delegate = self
    settings.isReleasedWhenClosed = false
    settings.center()
    settingsWindow = settings
    return settings
  }
  var preview: Palette?, ql: QLPreviewView?
  var comparison: CompareWindow?
  var grants =
    (try? JSONDecoder().decode([Grant].self, from: defaults.data(forKey: "sources") ?? Data()))
    ?? []
  var store = ImageStore(
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("app.quickattach.local/Images", isDirectory: true))
  var session = "", epoch = 0
  var current = [Candidate](), latest = [Candidate](), errors = Set<String>()
  var selected: Int?
  var previous: NSRunningApplication?
  private var reuseRows: [Candidate] = []
  private var reuseExpiry: Timer?
  private var renderedAt = 0.0
  private var normalHint = ""
  var hint = label("", 12)
  var refreshButton: NSButton?
  var message = ""
  var selectedFile: File? {
    guard let selected, current.indices.contains(selected) else { return nil }
    return current[selected].file
  }
  var dirty: Bool { current.map { $0.file } != latest.map { $0.file } }
  func applicationDidFinishLaunching(_ note: Notification) {
    NSApp.setActivationPolicy(.accessory)
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    status.button?.image = clipIcon()
    status.button?.setAccessibilityLabel("QuickAttach")
    status.button?.toolTip = L("QuickAttach · Right-click for Settings")
    status.button?.target = self
    status.button?.action = #selector(statusClick)
    status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    hot = HotKey { [weak self] in self?.toggle() }
    register()
    panel.colorSpace = .sRGB
    panel.contentView = glass
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.keyHandler = { [weak self] in self?.key($0) ?? false }
    panel.setAccessibilityLabel(L("QuickAttach Recent Files"))
    glass.wantsLayer = true
    glass.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    glass.layer?.cornerRadius = 19
    glass.layer?.masksToBounds = true
    index.update = { [weak self] rows, errors, epoch, origin, explicit in
      guard let self, self.epoch == epoch else { return }
      if self.diagnostics && self.latest.isEmpty && !rows.isEmpty { self.logPicker("ready") }
      let changed = self.errors != errors
      if changed || rows.map({ $0.file }) != self.latest.map({ $0.file }) { self.discardCache() }
      self.latest = rows
      self.errors = errors
      self.attachment.sync()
      if changed && self.hasSettings { self.drawSettings() }
      if self.panel.isVisible && origin == self.session {
        if (self.current.isEmpty || explicit) && !self.dragging && self.preview == nil
          && self.comparison == nil
        {
          self.refresh()
        } else {
          self.refreshButton?.isHidden = !self.dirty
          if self.dirty {
            self.say(L("Files changed. Press ⌘R to refresh."))
            if let f = self.selectedFile, self.preview != nil && !f.valid() { self.closePreview() }
            if let comparison = self.comparison, comparison.files.contains(where: { !$0.valid() }) {
              comparison.close()
            }
          }
        }
      }
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(wake), name: NSWorkspace.didMountNotification, object: nil)
    #if QA_PILOT
      store = ImageStore(
        FileManager.default.temporaryDirectory.appendingPathComponent(
          "app.quickattach.pilot/Images", isDirectory: true))
    #elseif QA_DRAG
      store = ImageStore(
        FileManager.default.temporaryDirectory.appendingPathComponent("app.quickattach.drag/Images")
      )
    #elseif QA_BENCH || QA_SMOKE
      store = ImageStore(
        URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Private"))
    #else
      maintenance()
      Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
        self?.maintenance()
      }
    #endif
    #if QA_PILOT
      runPilot(self)
    #elseif QA_DRAG
      runDragCheck(self)
    #elseif QA_SMOKE
      runSmoke(self)
    #elseif QA_BENCH
      runBench(self)
    #else
      configure()
      updateAccess()
      if !assistEnabled || grants.isEmpty { show() } else if !trusted { preferences() }
    #endif
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if !panel.isVisible && !hasSettings { show() }
    return true
  }
  func maintenance() {
    let ids = Set(current.map { $0.file.id })
    index.queue.async { self.store.clean(busy: ids) }
  }
  @objc func wake() { if !cleared { index.wake() } }
  private func discardCache() {
    reuseExpiry?.invalidate()
    reuseExpiry = nil
    reuseRows = []
    if !panel.isVisible {
      glass.reset()
      refreshButton = nil
    }
  }
  func configure(clear: Bool = false) {
    discardCache()
    attachment.hide()
    epoch += 1
    latest = []
    current = []
    errors = []
    selected = nil
    cleared = clear
    index.configure(grants, epoch: epoch, clear: clear)
    if panel.isVisible { render() }
  }
  func register() {
    let index = defaults.integer(forKey: "hot")
    conflict = !hot.set((0...HotKey.keys.count).contains(index) ? index : 0)
  }
  @objc func statusClick() {
    if NSApp.currentEvent?.type == .rightMouseUp {
      let menu = NSMenu()
      for (text, action) in [
        (L("Recent Files"), #selector(showFiles)), (L("Settings…"), #selector(preferences)),
        (L("About QuickAttach"), #selector(about)),
        (L("Quit QuickAttach"), #selector(quit)),
      ] {
        menu.addItem(withTitle: text, action: action, keyEquivalent: "").target = self
      }
      status.menu = menu
      status.button?.performClick(nil)
      status.menu = nil
    } else {
      toggle()
    }
  }
  @objc private func about() {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.orderFrontStandardAboutPanel(nil)
  }
  @objc func quit() {
    accessTimer?.invalidate()
    attachment.stop()
    NSApp.terminate(nil)
  }
  @objc func toggle() { if panel.isVisible { dismiss() } else { show() } }
  func show() {
    guard panel.attachedSheet == nil, settingsWindow?.attachedSheet == nil else { return }
    attachment.hide()
    if cleared { configure() }
    if let host = NSWorkspace.shared.frontmostApplication,
      host.processIdentifier != ProcessInfo.processInfo.processIdentifier
    {
      previous = host
    }
    session = UUID().uuidString
    index.open(session)
    message = ""
    settingsWindow?.close()
    if !reuseRows.isEmpty, ProcessInfo.processInfo.systemUptime - renderedAt < 8,
      reuseRows.count == latest.count,
      zip(reuseRows, latest).allSatisfy({ a, b in
        a.file == b.file && a.pick.recentAt == b.pick.recentAt && a.pick.reasons == b.pick.reasons
          && a.pick.conflictGroup == b.pick.conflictGroup
      })
    {
      reuseExpiry?.invalidate()
      reuseExpiry = nil
      current = latest
      selected = current.first?.pick.conflictGroup == nil ? 0 : nil
      hint.stringValue = normalHint
      hint.toolTip = normalHint
      refreshButton?.isHidden = true
    } else {
      refresh()
    }
    let screen =
      NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
    let b = screen.visibleFrame
    panel.setFrameTopLeftPoint(NSPoint(x: b.maxX - width - 24, y: b.maxY - 22))
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
  }
  @objc func dismiss() {
    guard !dragging, panel.attachedSheet == nil else { return }
    session = ""
    closePreview()
    comparison?.close()
    comparison = nil
    panel.orderOut(nil)
    let initial: Int? = current.first?.pick.conflictGroup == nil ? 0 : nil
    if !current.isEmpty, !dirty, selected == initial, message.isEmpty,
      !current.contains(where: { $0.file.temporary })
    {
      reuseRows = current
      reuseExpiry = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
        self?.discardCache()
      }
    } else {
      discardCache()
    }
    current = []
    selected = nil
    if NSApp.isActive { previous?.activate(options: []) }
    previous = nil
  }
  @objc func refresh() {
    guard !dragging else { return }
    current = latest
    selected = current.isEmpty || current.first?.pick.conflictGroup != nil ? nil : 0
    message = ""
    render()
  }
  func say(_ s: String) {
    message = s
    hint.stringValue = s
    hint.toolTip = s
  }
  func render() {
    discardCache()
    renderedAt = ProcessInfo.processInfo.systemUptime
    let height: CGFloat =
      current.isEmpty ? (grants.isEmpty ? 310 : 242) : CGFloat(current.count) * 64 + 166
    let top = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
    panel.setContentSize(NSSize(width: width, height: height))
    if panel.isVisible, let area = panel.screen?.visibleFrame {
      panel.setFrameTopLeftPoint(
        NSPoint(
          x: max(area.minX, min(area.maxX - width, top.x)),
          y: min(area.maxY, max(area.minY + height, top.y))))
    }
    glass.reset()
    let mark = NSImageView(
      image: NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)!)
    mark.symbolConfiguration = .init(pointSize: 17, weight: .semibold)
    mark.contentTintColor = .systemTeal
    glass.place(mark, 16, 14, 24, 25)
    glass.place(label("QuickAttach", 16, .semibold), 45, 15, 148, 24)
    let reload = glyph(L("Refresh ⌘R"), "arrow.clockwise", self, #selector(refresh))
    reload.isHidden = !dirty
    refreshButton = reload
    glass.place(reload, 288, 12, 32, 30)
    glass.place(glyph(L("Settings ⌘,"), "gearshape", self, #selector(preferences)), 326, 12, 32, 30)
    glass.place(glyph(L("Close Esc"), "xmark", self, #selector(dismiss)), 364, 12, 30, 30)
    var y: CGFloat = 52
    if current.isEmpty {
      emptyState()
    }
    for (i, c) in current.enumerated() {
      let row = Row(c, selected == i, pathLabel(c.file, among: current), width - 24)
      row.choose = { [weak self] in self?.select(i) }
      row.preview = { [weak self] in self?.peek() }
      row.authorize = { [weak self] in
        guard let self, self.resolve(c.file, retain: true) else { return false }
        self.dragging = true
        return true
      }
      row.finish = { [weak self] op in
        guard let self else { return }
        self.dragging = false
        #if QA_DRAG
          print("source ended", op.rawValue)
          fflush(stdout)
        #endif
        if op.contains(.copy) {
          try? self.store.retainFile(c.file)
          self.dismiss()
        } else {
          self.say(L("Drop canceled. You can try again."))
        }
      }
      glass.place(row, 12, y, width - 24, 60)
      y += 64
    }
    if !current.isEmpty {
      let see = button(L("Preview"), self, #selector(peek), "eye")
      see.isEnabled = selected != nil
      glass.place(see, 12, y + 3, 94, 30)
      let reveal = button(L("Finder"), self, #selector(finder), "folder")
      reveal.toolTip = L("Show in Finder ↩")
      reveal.isEnabled = selected != nil
      glass.place(reveal, 106, y + 3, 79, 30)
      let copy = glyph(L("Copy Path ⌘C"), "doc.on.doc", self, #selector(copyPath))
      copy.isEnabled = selected != nil
      glass.place(copy, 187, y + 4, 30, 28)
      if let f = selectedFile, f.temporary {
        glass.place(button(L("Save Copy…"), self, #selector(saveCopy)), 222, y + 3, 98, 30)
        glass.place(
          glyph(L("Remove from List"), "minus.circle", self, #selector(removePaste)), 325, y + 3,
          30, 30)
      } else if pair != nil {
        let b = button(L("Compare PDFs…"), self, #selector(compare), "rectangle.split.2x1")
        glass.place(b, 237, y + 3, 160, 30)
      }
      y += 40
    } else {
      y = grants.isEmpty ? 252 : 184
    }
    let line = NSBox()
    line.boxType = .separator
    glass.place(line, 16, y, width - 32, 1)
    let paste = button(L("Paste Image"), self, #selector(pasteImage), "clipboard")
    paste.toolTip = L("⌘V · Saves a temporary PNG for at least 24 hours")
    glass.place(paste, 12, y + 12, 116, 32)
    hint = label("", 12, .regular, .secondaryLabelColor)
    glass.place(hint, 137, y + 19, width - 149, 20)
    let normal =
      selectedFile?.temporary == true
      ? L("Temporary PNG · Kept at least 24 hours")
      : current.isEmpty
        ? L("⌘V · Clipboard read only on paste")
        : selected == nil
          ? L("Similar files · Select or compare") : L("Drag to copy · Space to preview")
    hint.stringValue =
      message.isEmpty
      ? (errors.isEmpty ? normal : L("Folder unavailable. Check Settings.")) : message
    hint.toolTip = hint.stringValue
    normalHint = hint.stringValue
    panel.invalidateShadow()
  }
  func select(_ i: Int) {
    guard current.indices.contains(i), !dragging else { return }
    selected = i
    message = ""
    render()
    if let view = glass.subviews.compactMap({ $0 as? Row }).first(where: { $0.selected }) {
      NSAccessibility.post(element: view, notification: .selectedChildrenChanged)
    }
  }
  func key(_ e: NSEvent) -> Bool {
    if dragging || panel.attachedSheet != nil { return false }
    let cmd = e.modifierFlags.contains(.command)
    if cmd {
      switch e.charactersIgnoringModifiers?.lowercased() {
      case "q": quit()
      case ",": preferences()
      case "v": pasteImage()
      case "c": copyPath()
      case "r":
        refresh()
        index.wake()
      case "w": dismiss()
      case "d": compare()
      case "o": addFolder()
      default: return false
      }
    } else {
      if e.modifierFlags.intersection([.control, .option, .shift]).isEmpty,
        let number = Int(e.charactersIgnoringModifiers ?? ""), (1...5).contains(number),
        current.indices.contains(number - 1)
      {
        select(number - 1)
        return true
      }
      switch e.keyCode {
      case 53: dismiss()
      case 49: peek()
      case 36, 76: finder()
      case 125: select(min((selected ?? -1) + 1, current.count - 1))
      case 126: select(max(0, (selected ?? current.count) - 1))
      default: return false
      }
    }
    return true
  }
  func resolve(_ f: File, retain: Bool = false) -> Bool {
    guard PickerRules.eligible(f, grants: grants), f.valid()
    else {
      say(L("File changed or unavailable. Press ⌘R."))
      index.wake()
      return false
    }
    if retain {
      do { try store.retainFile(f) } catch {
        say(L("Could not extend image retention."))
        return false
      }
    }
    return true
  }
  @objc func finder() {
    if let f = selectedFile, resolve(f, retain: true) {
      dismiss()
      NSWorkspace.shared.activateFileViewerSelecting([f.url])
    }
  }
  @objc func copyPath() {
    if let f = selectedFile, resolve(f, retain: true) {
      NSPasteboard.general.clearContents()
      say(
        NSPasteboard.general.setString(f.url.path, forType: .string)
          ? L("Path copied") : L("Could not copy path"))
    }
  }
  @objc func pasteImage() { importImage(.general) }
  func importImage(_ pb: NSPasteboard) {
    guard
      let type = pb.availableType(from: [.png, .tiff, .init("public.jpeg"), .init("public.heic")]),
      let data = pb.data(forType: type)
    else {
      say(L("Check the clipboard and paste access."))
      return
    }
    let token = session
    let e = epoch
    say(L("Creating temporary PNG…"))
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { try self.store.make(data) }
      DispatchQueue.main.async {
        guard self.session == token, self.epoch == e else { return }
        switch result {
        case .success(let f): self.index.add(f, session: token, epoch: e)
        case .failure(Failure.limit): self.say(L("Image exceeds 40 MP or 64 MiB"))
        case .failure: self.say(L("Could not read or save image"))
        }
      }
    }
  }
  @objc func removePaste() { if let f = selectedFile, f.temporary { index.remove(f) } }
  @objc func saveCopy() {
    guard let f = selectedFile, resolve(f) else { return }
    let p = NSSavePanel()
    p.nameFieldStringValue = f.name
    p.allowedContentTypes = [.png]
    p.beginSheetModal(for: panel) { r in
      if r == .OK, let target = p.url, self.resolve(f) {
        do {
          try FileManager.default.copyItem(at: f.url, to: target)
          self.say(L("Copy saved"))
        } catch { self.say(L("Could not save. Try another name.")) }
      }
    }
  }
  @objc func peek() {
    guard preview == nil, comparison == nil, let f = selectedFile, resolve(f) else { return }
    let b = panel.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
    let win = Palette(
      contentRect: NSRect(
        x: 0, y: 0, width: min(720, b.width - 80), height: min(780, b.height - 120)),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    win.title = f.name
    win.level = .floating
    win.delegate = self
    win.isReleasedWhenClosed = false
    win.hidesOnDeactivate = false
    let view = QLPreviewView(frame: win.contentView!.bounds, style: .normal)!
    view.autoresizingMask = [.width, .height]
    view.previewItem = f.url as NSURL
    win.contentView?.addSubview(view)
    ql = view
    preview = win
    win.keyHandler = { [weak self] e in
      if e.keyCode == 49 || e.keyCode == 53
        || (e.modifierFlags.contains(.command) && e.charactersIgnoringModifiers == "w")
      {
        self?.closePreview()
        return true
      }
      return false
    }
    win.center()
    win.makeKeyAndOrderFront(nil)
  }
  func closePreview() { preview?.close() }
  func windowWillClose(_ notification: Notification) {
    if let window = notification.object as? NSWindow, window === settingsWindow {
      settingsWindow = nil
      // A settings session allocates a much larger drawing surface than the
      // usual accessory. Give its freed pages back after AppKit drains the
      // close event, away from the main thread and the picker queue.
      DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 1) {
        _ = malloc_zone_pressure_relief(nil, 0)
      }
      return
    }
    if notification.object as? NSWindow === preview {
      ql?.close()
      ql = nil
      preview = nil
      if panel.isVisible && !session.isEmpty {
        panel.makeKeyAndOrderFront(nil)
        if let f = selectedFile { _ = resolve(f) }
      }
    }
  }
}
let application = NSApplication.shared
let delegate = App()
application.delegate = delegate
application.run()
