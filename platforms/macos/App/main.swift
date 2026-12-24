import AppKit
import ApplicationServices
import QuickLookUI
import Shared

#if QA_PREVIEW
  let previewDomain = "app.quickattach.preview." + UUID().uuidString
  let defaults = UserDefaults(suiteName: previewDomain)!
#else
  let defaults = UserDefaults.standard
#endif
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
  lazy var updates = Updates(self)
  var canInterruptForUpdate: Bool {
    firstRun == nil && !dragging && !panel.isVisible && preview == nil && comparison == nil
      && settingsWindow?.attachedSheet == nil && !attachment.choosingFile
      && !accessGuide.active && NSApp.modalWindow == nil
  }
  var firstRun: FirstRunPanel?
  var pickerScope: PickerScope { PickerScope.current }
  var assistEnabled: Bool { pickerScope != .off }
  var bindings = FileBindings()
  var shortcutPage = false
  var recording: FileCommand?
  var shortcutNotice: String?
  var accessTimer: Timer?
  var trusted = false
  lazy var accessGuide = AccessGuide(self)
  private var accessObserver: NSObjectProtocol?
  // A saved scope says nothing about the running executable's
  // permission. History is only for explaining how to restore lost access.
  var suggestionAccess: SuggestionAccess {
    guard assistEnabled else { return .off }
    if trusted { return .active }
    return defaults.bool(forKey: "hadBrowserAccess") ? .restore : .pending
  }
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
      let enabled = assistEnabled
      let allowed = enabled && AXIsProcessTrusted()
      if !enabled || allowed { accessGuide.stop() }
      if allowed && !trusted { defaults.set(true, forKey: "hadBrowserAccess") }
      // A user can go straight from Privacy & Security to their browser.
      // Recheck on that handoff as well as on the fallback timer.
      if enabled && !allowed {
        if accessObserver == nil {
          accessObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
          ) { [weak self] _ in
            self?.updateAccess()
          }
        }
      } else if let observer = accessObserver {
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
        accessObserver = nil
      }
      if allowed != trusted {
        trusted = allowed
        logPicker(allowed ? "assist-on" : "assist-off")
        if allowed { attachment.start() } else { attachment.stop() }
        firstRun?.refresh()
        if hasSettings { drawSettings() }
        if panel.isVisible { updateHeading() }
      } else if allowed {
        // Activation can be posted before frontmostApplication settles. This
        // already-running permission check also repairs a missed handoff.
        attachment.recoverForeground()
      }
      if !assistEnabled {
        accessTimer?.invalidate()
        accessTimer = nil
      } else if accessTimer == nil {
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
          self?.updateAccess()
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        accessTimer = timer
      }
    #endif
  }
  private var settingsWindow: NSWindow?
  var hasSettings: Bool { settingsWindow?.isVisible == true }
  // Probe the foreground app even if Suggested Files was left open during
  // setup. Only yield the manual window after confirming an actual file dialog.
  var canShowSuggestions: Bool {
    // Read-only preview and comparison windows can yield with Suggested Files.
    // A mouse gesture or an unanswered modal question must finish first.
    !updates.installing && !dragging && settingsWindow?.attachedSheet == nil
      && panel.attachedSheet == nil && preview?.attachedSheet == nil
      && comparison?.attachedSheet == nil && (!panel.isVisible || !manualRowPressed)
  }
  var canFollowFinder: Bool {
    canShowSuggestions && !panel.isVisible && !cleared
  }
  #if QA_PREVIEW
    var pressedMouseButtonsForTest: Int?
  #endif
  private var manualRowPressed: Bool {
    #if QA_PREVIEW
      let buttons = pressedMouseButtonsForTest ?? NSEvent.pressedMouseButtons
    #else
      let buttons = NSEvent.pressedMouseButtons
    #endif
    return buttons & 1 != 0
      && recentScroll?.items.values.contains { ($0 as? Row)?.down != nil } == true
  }
  func yieldToFileDialog() {
    guard canShowSuggestions else { return }
    // A verified file dialog is also a request to open the panel. History
    // stays empty until then, even if the app is already in front.
    if cleared { resumeFiles() }
    if firstRun?.result != nil && trusted { firstRun?.close() }
    guard panel.isVisible else { return }
    previous = nil
    dismiss()
  }
  var settings: NSWindow {
    if let settingsWindow { return settingsWindow }
    let settings = Palette(
      contentRect: NSRect(x: 0, y: 0, width: 564, height: 570),
      styleMask: [.borderless], backing: .buffered, defer: true)
    settings.backgroundColor = .clear
    settings.isOpaque = false
    settings.hasShadow = true
    settings.hidesOnDeactivate = false
    settings.keyHandler = { [weak settings, weak self] event in
      if self?.captureShortcut(event) == true { return true }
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
  var preview: Palette?
  var quickLook: FilePreview?
  var previewedSuggestion: File? { quickLook?.isSuggestion == true ? quickLook?.file : nil }
  var comparison: CompareWindow?
  var grants =
    (try? JSONDecoder().decode([Grant].self, from: defaults.data(forKey: "sources") ?? Data()))
    ?? []
  var store = ImageStore(
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("app.quickattach.local/Images", isDirectory: true))
  var session = "", epoch = 0
  var current = [Candidate](), latest = [Candidate](), errors = Set<String>()
  private(set) var preparingFiles = false
  var selected: Int?
  private var manualUntouched = false
  private var fileAction: Progress?
  private(set) weak var recentScroll: FileScrollView?
  var previous: NSRunningApplication?
  private var reuseRows: [Candidate] = []
  private var reuseExpiry: Timer?
  private var renderedAt = 0.0
  private let heading = label("QuickAttach", 16, .semibold)
  private let mark = NSImageView()
  private lazy var allowSuggestions: NSButton = {
    let link = NSButton(
      title: L("Allow Access…"), target: self, action: #selector(openAccessSettings))
    link.bezelStyle = .rounded
    link.controlSize = .small
    link.setAccessibilityLabel(L("Allow automatic suggestions"))
    return link
  }()
  private var clearMessage: DispatchWorkItem?
  enum Tone { case info, success, warning }
  private var tone = Tone.info
  private(set) var message = "" {
    didSet {
      clearMessage?.cancel()
      clearMessage = nil
    }
  }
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
    panel.setAccessibilityLabel(L("QuickAttach Suggested Files"))
    glass.wantsLayer = true
    glass.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    glass.layer?.cornerCurve = .continuous
    glass.layer?.cornerRadius = 20
    glass.layer?.masksToBounds = true
    glass.onPointerExit = { [weak self] in self?.followManual() }
    NotificationCenter.default.addObserver(
      self, selector: #selector(sheetFinished),
      name: NSWindow.didEndSheetNotification, object: panel)
    index.update = { [weak self] rows, errors, epoch, origin, explicit in
      guard let self, self.epoch == epoch else { return }
      if self.diagnostics && self.latest.isEmpty && !rows.isEmpty { self.logPicker("ready") }
      let changed = self.errors != errors || self.preparingFiles
      self.preparingFiles = false
      let newFiles = !rows.elementsEqual(self.latest, by: { $0.file == $1.file })
      if changed || newFiles { self.discardCache() }
      self.latest = rows
      self.errors = errors
      // The preview can already contain a newer save than the pinned row.
      // Revalidate the item being displayed, never a list index.
      self.quickLook?.reconcile()
      if changed || newFiles { self.attachment.sync() }
      if changed && self.hasSettings { self.drawSettings() }
      if self.panel.isVisible && origin == self.session {
        if let comparison = self.comparison, comparison.files.contains(where: { !$0.valid() }) {
          comparison.close()
        }
        self.followManual(explicit: explicit)
        if changed {
          if self.current.isEmpty { self.render() } else { self.updateHeading() }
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
      if FirstRun.needed(in: defaults) {
        firstRun = FirstRunPanel(self)
        firstRun?.present()
      } else {
        configure()
        updateAccess()
        if CommandLine.arguments.contains("--updated") {
          if assistEnabled && !trusted && CommandLine.arguments.contains("--previously-trusted") {
            defaults.set(true, forKey: "hadBrowserAccess")
            preferences()
          }
        } else if !assistEnabled || grants.isEmpty || !trusted {
          show()
        }
      }
      updates.schedule()
    #endif
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if !panel.isVisible && !hasSettings { show() }
    return true
  }
  func applyFirstRun(_ result: FirstRun.Result) {
    do {
      try result.save(in: defaults)
    } catch {
      say(L("Could not save your settings."), .warning, persistent: true)
    }
    grants = result.grants
    configure()
    updateAccess()
  }
  func canLeaveSetup() -> Bool {
    if updates.installing { return false }
    guard let firstRun else { return true }
    if firstRun.result == nil {
      firstRun.present()
      return false
    }
    firstRun.close()
    return true
  }
  func maintenance() {
    let ids = Set(current.map { $0.file.id } + [quickLook?.file.id].compactMap { $0 })
    index.queue.async { self.store.clean(busy: ids) }
  }
  @objc func wake(_ note: Notification) {
    if !cleared { index.wake() }
    if note.name == NSWorkspace.didWakeNotification { updates.afterWake() }
  }
  func discardCache() {
    reuseExpiry?.invalidate()
    reuseExpiry = nil
    reuseRows = []
    if !panel.isVisible {
      glass.reset()
    }
  }
  func configure(clear: Bool = false) {
    fileAction?.cancel()
    discardCache()
    attachment.hide()
    epoch += 1
    latest = []
    current = []
    errors = []
    selected = nil
    if clear {
      cleared = true
      preparingFiles = false
      index.configure(grants, epoch: epoch, clear: true)
    } else {
      resumeFiles()
    }
    if panel.isVisible { render() }
  }
  private func resumeFiles() {
    cleared = false
    preparingFiles = grants.contains(where: { $0.enabled })
    index.configure(grants, epoch: epoch)
  }
  func register() {
    let index = defaults.integer(forKey: "hot")
    conflict = !hot.set((0...HotKey.keys.count).contains(index) ? index : 0)
  }
  @objc func statusClick() {
    if NSApp.currentEvent?.type == .rightMouseUp {
      let menu = NSMenu()
      for (text, action) in [
        (L("Suggested Files"), #selector(showFiles)), (L("Settings…"), #selector(preferences)),
        (L("About QuickAttach"), #selector(about)),
        (L("Quit QuickAttach"), #selector(quit)),
      ] {
        if action == #selector(about), updates.enabled {
          menu.addItem(
            withTitle: updates.availableVersion.map { L("Update to %@…", $0) }
              ?? L("Check for Updates…"), action: #selector(checkForUpdates),
            keyEquivalent: ""
          ).target = self
        }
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
    guard !updates.installing else { return }
    accessTimer?.invalidate()
    accessGuide.stop()
    attachment.stop()
    NSApp.terminate(nil)
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    updates.installing ? .terminateCancel : .terminateNow
  }
  @objc func toggle() {
    if !panel.isVisible {
      show()
    } else if !NSApp.isActive && preview == nil && comparison == nil && !dragging
      && panel.attachedSheet == nil
    {
      // After revealing a file in Finder, the next shortcut brings the
      // existing selection back to the keyboard instead of hiding it.
      NSApp.activate(ignoringOtherApps: true)
      panel.makeKeyAndOrderFront(nil)
    } else {
      dismiss()
    }
  }
  func show() {
    guard canLeaveSetup(), panel.attachedSheet == nil, settingsWindow?.attachedSheet == nil else {
      return
    }
    attachment.hide()
    if cleared { configure() }
    if let host = NSWorkspace.shared.frontmostApplication,
      host.processIdentifier != ProcessInfo.processInfo.processIdentifier
    {
      previous = host
    }
    session = UUID().uuidString
    index.setVisible(true)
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
      recentScroll?.move(to: 0)
      selected = current.first?.pick.conflictGroup == nil ? 0 : nil
      updateHeading()
    } else {
      refresh()
    }
    manualUntouched = true
    let screen =
      NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
    let b = screen.visibleFrame
    panel.setFrameTopLeftPoint(NSPoint(x: b.maxX - width - 24, y: b.maxY - 22))
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
  }
  @objc func dismiss() {
    guard !dragging, panel.attachedSheet == nil else { return }
    fileAction?.cancel()
    session = ""
    index.setVisible(false)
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
  private var canRefreshManual: Bool {
    !dragging && preview == nil && comparison == nil && panel.attachedSheet == nil
  }
  @objc private func sheetFinished() {
    DispatchQueue.main.async { [weak self] in self?.followManual() }
  }

  // Keep an explicit choice by identity, never by its old row number.
  // Releasing a drag/press, dismissing a sheet or closing a preview resumes
  // the same live feed; no further file event is needed.
  func followManual(explicit: Bool = false) {
    guard panel.isVisible, !session.isEmpty, dirty else { return }
    guard canRefreshManual, !manualRowPressed else { return }
    let incoming = explicit ? latest : recentScroll?.following(latest, from: current) ?? latest
    guard !current.elementsEqual(incoming, by: { $0.file == $1.file }) else { return }
    let anchor = explicit ? nil : recentScroll?.anchor(in: current)
    let selection = selectedFile
    current = incoming
    if explicit || manualUntouched {
      selected = current.isEmpty || current.first?.pick.conflictGroup != nil ? nil : 0
      if explicit { manualUntouched = false }
    } else {
      selected = selection.flatMap { file in
        current.firstIndex {
          $0.file.id == file.id && $0.file.source == file.source && $0.file.url == file.url
        }
      }
    }
    if explicit { message = "" }
    render(position: anchor?.restored(in: current) ?? 0)
  }

  func refresh(followChanges: Bool = false) {
    guard !dragging else { return }
    let anchor = followChanges ? recentScroll?.anchor(in: current) : nil
    manualUntouched = true
    current = latest
    selected = current.isEmpty || current.first?.pick.conflictGroup != nil ? nil : 0
    message = ""
    render(position: anchor?.restored(in: current) ?? 0)
  }
  @objc func reloadFiles() {
    index.reconcile(full: true)
  }
  func say(_ s: String, _ style: Tone = .warning, persistent: Bool = false) {
    message = s
    tone = style
    updateHeading()
    if panel.isVisible && NSWorkspace.shared.isVoiceOverEnabled {
      NSAccessibility.post(
        element: panel, notification: .announcementRequested,
        userInfo: [
          .announcement: s, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
    guard !persistent else { return }
    let clear = DispatchWorkItem { [weak self] in
      self?.message = ""
      self?.updateHeading()
    }
    clearMessage = clear
    DispatchQueue.main.asyncAfter(deadline: .now() + (style == .success ? 2 : 5), execute: clear)
  }

  private let headerCenter: CGFloat = 26
  private let listInset: CGFloat = 12
  private var columns: FileColumns { FileColumns(width: width - listInset * 2, large: true) }

  private func updateHeading() {
    let fallback =
      !errors.isEmpty
      ? L("Folder unavailable. Check Settings.")
      : (selectedFile?.temporary == true ? L("Temporary PNG · Kept at least 24 hours") : "")
    let status = message.isEmpty ? fallback : message
    let idle = status.isEmpty
    let kind = message.isEmpty ? (errors.isEmpty ? Tone.info : .warning) : tone
    let symbol: String
    let tint: NSColor
    switch kind {
    case .info: (symbol, tint) = (idle ? "paperclip" : "info.circle", .systemTeal)
    case .success: (symbol, tint) = ("checkmark.circle.fill", .systemGreen)
    case .warning: (symbol, tint) = ("exclamationmark.triangle.fill", .systemOrange)
    }
    mark.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    mark.symbolConfiguration = .init(pointSize: idle ? 17 : 15, weight: .semibold)
    mark.contentTintColor = tint
    heading.stringValue = idle ? L("Suggested Files") : status
    heading.font = .systemFont(ofSize: idle ? 16 : 12, weight: idle ? .semibold : .medium)
    heading.maximumNumberOfLines = idle ? 1 : 2
    heading.lineBreakMode = .byWordWrapping
    let start = current.isEmpty ? 45 : listInset + columns.textStart - 2
    heading.centerLine(x: start, y: headerCenter, width: (idle ? 202 : 285) - start)
    heading.toolTip = idle ? nil : status
    let offerAccess = idle && suggestionAccess.needsPermission
    if offerAccess {
      allowSuggestions.toolTip = suggestionAccess.detail
      if allowSuggestions.superview == nil {
        glass.place(allowSuggestions, 201, headerCenter - 13, 89, 26)
      }
    } else {
      allowSuggestions.removeFromSuperview()
    }
    recentScroll?.showsRange = idle && !offerAccess
    recentScroll?.rangeLabel.centerLine(x: 202, y: headerCenter, width: 84)
  }

  func render(position: CGFloat = 0) {
    discardCache()
    renderedAt = ProcessInfo.processInfo.systemUptime
    let shown = min(current.count, Placement.visibleCount)
    let height: CGFloat =
      current.isEmpty ? (grants.isEmpty ? 258 : 175) : CGFloat(shown) * 64 + 60
    let top = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
    panel.setContentSize(NSSize(width: width, height: height))
    if panel.isVisible, let area = panel.screen?.visibleFrame {
      panel.setFrameTopLeftPoint(
        NSPoint(
          x: max(area.minX, min(area.maxX - width, top.x)),
          y: min(area.maxY, max(area.minY + height, top.y))))
    }
    glass.reset()
    let markX = current.isEmpty ? 28 : listInset + columns.iconCenter
    glass.place(mark, markX - 12, headerCenter - 13, 24, 26)
    glass.addSubview(heading)
    glass.place(
      glyph(L("More Actions"), "ellipsis.circle", self, #selector(showActions(_:))),
      290, headerCenter - 15, 32, 30)
    glass.place(
      glyph(L("Settings ⌘,"), "gearshape", self, #selector(preferences)), 326, headerCenter - 15,
      32, 30)
    glass.place(
      glyph(L("Close Esc"), "xmark", self, #selector(dismiss)), 363, headerCenter - 15, 30, 30)
    let y: CGFloat = 52
    if current.isEmpty {
      emptyState()
    } else {
      let scroll = FileScrollView()
      recentScroll = scroll
      glass.addSubview(scroll)
      glass.addSubview(scroll.rangeLabel)
      scroll.arrange(
        frame: CGRect(
          x: listInset, y: y, width: width - 2 * listInset, height: CGFloat(shown) * 64 - 4),
        count: current.count, horizontal: false, rowHeight: 60, gap: 4)
      let keyHelp = fileActionHelp
      let labels = FolderLabels(current)
      scroll.bind(position: position) { [weak self, current, selected] i, rowWidth in
        let c = current[i]
        let row = Row(c, selected == i, labels[c.file], rowWidth)
        if !keyHelp.isEmpty {
          row.toolTip = (row.toolTip ?? "") + "\n" + keyHelp
          row.setAccessibilityHelp(keyHelp)
        }
        row.choose = { [weak self] in
          guard let self, self.current.indices.contains(i), self.current[i].file == c.file else {
            return
          }
          self.select(i)
        }
        row.released = { [weak self] in
          DispatchQueue.main.async { self?.followManual() }
        }
        row.preview = { [weak self] in self?.peek() }
        row.actions = { [weak self] in self?.fileMenu(for: c.file) }
        row.authorize = { [weak self] in
          guard let self, self.resolve(c.file, retain: true) else { return false }
          self.manualUntouched = false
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
            self.followManual()
            self.say(L("Drop canceled"), .info)
          }
        }
        return row
      }
    }
    updateHeading()
    panel.invalidateShadow()
  }
  func select(_ i: Int) {
    guard current.indices.contains(i), !dragging else { return }
    fileAction?.cancel()
    manualUntouched = false
    selected = i
    message = ""
    render(position: recentScroll?.position ?? 0)
    recentScroll?.reveal(i)
    if let view = recentScroll?.items[i] as? Row {
      NSAccessibility.post(element: view, notification: .selectedChildrenChanged)
    }
  }
  func key(_ e: NSEvent) -> Bool {
    if dragging || panel.attachedSheet != nil { return false }
    if FileShortcut(e)?.isStandardEdit == true { return false }
    if e.isARepeat && (e.keyCode == 53 || e.modifierFlags.contains(.command)) { return true }
    if let action = bindings.action(for: e) {
      if !e.isARepeat { performFileCommand(action) }
      return true
    }
    let modifiers = e.modifierFlags.intersection(FileShortcut.mask)
    if modifiers == .command {
      switch e.charactersIgnoringModifiers?.lowercased() {
      case "q": quit()
      case ",": preferences()
      case "r": reloadFiles()
      case "w": dismiss()
      case "o": addFolder()
      default: return false
      }
    } else {
      guard modifiers.isEmpty else { return false }
      // After wheel scrolling, keyboard navigation starts in the visible
      // page rather than jumping to an offscreen selection.
      let page = Placement.visibleCount
      let first = min(max(0, current.count - page), Int((recentScroll?.position ?? 0).rounded()))
      let last = min(first + page - 1, current.count - 1)
      let cursor = selected.flatMap { $0 >= first && $0 <= last ? $0 : nil }
      if e.modifierFlags.intersection([.control, .option, .shift]).isEmpty,
        let number = Int(e.charactersIgnoringModifiers ?? ""), (1...page).contains(number),
        current.indices.contains(first + number - 1)
      {
        select(first + number - 1)
        return true
      }
      switch e.keyCode {
      case 53: dismiss()
      case 115: select(0)
      case 119: select(current.count - 1)
      case 116, 121:
        let shift = e.keyCode == 116 ? -page : page
        recentScroll?.move(to: CGFloat(first + shift))
        select(min(current.count - 1, max(0, (cursor ?? first) + shift)))
      case 125: select(min((cursor ?? (first - 1)) + 1, current.count - 1))
      case 126: select(max(0, (cursor ?? (last + 1)) - 1))
      default: return false
      }
    }
    return true
  }
  func resolve(_ f: File, retain: Bool = false) -> Bool {
    guard PickerRules.eligible(f, grants: grants), f.valid()
    else {
      index.reconcile()
      DispatchQueue.main.async { [weak self] in self?.followManual() }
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
  // If a write races a preview or Finder request, wait off the main thread.
  // A later gesture, new session, different grant or replacement cancels it.
  private func withSelection(retain: Bool = false, perform: @escaping (File) -> Void) {
    guard let file = selectedFile else { return }
    fileAction?.cancel()
    if resolve(file, retain: retain) {
      perform(file)
      return
    }
    guard !file.temporary, PickerRules.eligible(file, grants: grants) else { return }
    let action = Progress(totalUnitCount: 1)
    let origin = session
    let revision = epoch
    fileAction = action
    DispatchQueue.global(qos: .userInitiated).async {
      guard let next = PickerRules.stableVersion(of: file, valid: { !action.isCancelled }) else {
        return
      }
      DispatchQueue.main.async {
        guard !action.isCancelled, self.session == origin, self.epoch == revision,
          self.panel.isVisible, self.canRefreshManual, !self.manualRowPressed,
          self.selectedFile?.id == file.id, self.selectedFile?.url == file.url,
          self.resolve(next, retain: retain)
        else { return }
        perform(next)
      }
    }
  }
  @objc func finder() {
    withSelection(retain: true) { file in
      self.manualUntouched = false
      // Finder becomes active. Keep this floating panel and scroll position
      // available for the next file or drag, without reactivating QuickAttach.
      self.previous = nil
      self.revealInFinder(file)
    }
  }
  #if QA_PREVIEW
    var testReveal: ((URL) -> Void)?
  #endif
  func revealInFinder(_ file: File) {
    #if QA_PREVIEW
      testReveal?(file.url)
    #else
      NSWorkspace.shared.activateFileViewerSelecting([file.url])
    #endif
  }
  @objc func copyPath() {
    withSelection(retain: true) { f in
      NSPasteboard.general.clearContents()
      let copied = NSPasteboard.general.setString(f.url.path, forType: .string)
      self.say(copied ? L("Path copied") : L("Could not copy path"), copied ? .success : .warning)
    }
  }
  @objc func pasteImage() { importImage(.general) }
  func importImage(_ pb: NSPasteboard) {
    guard
      let type = pb.availableType(from: [.png, .tiff, .init("public.jpeg"), .init("public.heic")]),
      let data = pb.data(forType: type)
    else {
      say(L("No image on the clipboard"))
      return
    }
    let token = session
    let e = epoch
    say(L("Creating temporary PNG…"), .info)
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
          self.say(L("Copy saved"), .success)
        } catch { self.say(L("Could not save. Try another name.")) }
      }
    }
  }
  @objc func peek() {
    guard preview == nil, comparison == nil, selectedFile != nil else { return }
    manualUntouched = false
    withSelection { self.previewFile($0) }
  }
  func previewFile(_ f: File, alongside picker: NSPanel? = nil) {
    guard preview == nil, comparison == nil else { return }
    let b = (picker ?? panel).screen?.visibleFrame ?? NSScreen.main!.visibleFrame
    var style: NSWindow.StyleMask = [.titled, .closable, .resizable]
    if picker != nil { style.insert(.nonactivatingPanel) }
    let win = Palette(
      contentRect: NSRect(
        x: 0, y: 0, width: min(720, b.width - 80), height: min(780, b.height - 120)),
      styleMask: style, backing: .buffered, defer: false)
    if picker != nil {
      win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }
    win.title = f.name
    win.level = .floating
    win.delegate = self
    win.isReleasedWhenClosed = false
    win.hidesOnDeactivate = false
    let content = FilePreview(owner: self, window: win, file: f, isSuggestion: picker != nil)
    quickLook = content
    preview = win
    let browserPreview = picker != nil
    win.keyHandler = { [weak self] e in
      guard let self else { return false }
      let close =
        e.keyCode == 53
        || (e.modifierFlags.intersection(FileShortcut.mask) == .command
          && e.charactersIgnoringModifiers?.lowercased() == "w")
      let toggle =
        !browserPreview
        ? self.bindings.action(for: e) == .preview
        : e.keyCode == 49 && e.modifierFlags.intersection(FileShortcut.mask).isEmpty
      guard close || toggle else { return false }
      if !e.isARepeat { self.closePreview() }
      return true
    }
    win.setFrameOrigin(NSPoint(x: b.midX - win.frame.width / 2, y: b.midY - win.frame.height / 2))
    #if !QA_PREVIEW
      win.makeKeyAndOrderFront(nil)
    #endif
  }
  func closePreview() { preview?.close() }
  func windowWillClose(_ notification: Notification) {
    if let window = notification.object as? NSWindow, window === settingsWindow {
      recording = nil
      shortcutNotice = nil
      shortcutPage = false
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
      let suggestion = quickLook?.isSuggestion == true
      quickLook?.finish()
      quickLook = nil
      preview = nil
      if suggestion {
        DispatchQueue.main.async { [weak self] in self?.attachment.sync() }
        return
      }
      if panel.isVisible && !session.isEmpty {
        panel.makeKeyAndOrderFront(nil)
        followManual()
      }
    }
  }
}
let application = NSApplication.shared
#if QA_VIEW_CHECK
  runPickerViewCheck()
#else
  let delegate = App()
  application.delegate = delegate
  application.run()
#endif
