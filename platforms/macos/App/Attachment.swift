import AppKit
import ApplicationServices
import Bridge
import Shared

private final class PartnerSurface: PanelSurface {
  override var isFlipped: Bool { true }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }
  func updateColors() {
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    layer?.backgroundColor =
      NSColor(
        srgbRed: dark ? 0.155 : 0.99,
        green: dark ? 0.16 : 0.99, blue: dark ? 0.174 : 0.995, alpha: 1
      ).cgColor
    layer?.borderWidth = 0.5
    layer?.borderColor = (dark ? NSColor.white : .black).withAlphaComponent(0.19).cgColor
    for child in subviews { child.needsDisplay = true }
  }
}
private final class PartnerPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  let host: PickerHost
  let total: Int
  var buttons: [SelectButton] { scroll.items.values.compactMap { $0 as? SelectButton } }
  private var notice: Selection?
  private(set) var confirmation: (result: Selection, file: File, until: TimeInterval)?
  private weak var marked: SelectButton?
  private var clearNotice: DispatchWorkItem?
  private let icon: NSImageView
  private let heading: NSTextField
  private static let headerCenter: CGFloat = 21
  private let emptyMessage = label("", 12, .regular, .secondaryLabelColor)
  private let manageFolders: NSButton
  private let dismissButton: NSButton
  private lazy var swapButton = glyph(
    L("Move suggestions to the other side"), "arrow.left.arrow.right", self, #selector(swapSide))
  let scroll = FileScrollView()
  private lazy var back = glyph(L("Previous files"), "chevron.left", self, #selector(previousPage))
  private lazy var forward = glyph(L("More files"), "chevron.right", self, #selector(nextPage))
  private var layout: Placement?
  private var swapped = false

  init(host: PickerHost, count: Int, owner: Attachment, placement: Placement) {
    self.host = host
    icon = NSImageView(
      image: NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)!)
    icon.contentTintColor = .systemTeal
    heading = NSTextField(wrappingLabelWithString: "")
    dismissButton = glyph(L("Dismiss Suggestions"), "xmark", owner, #selector(Attachment.close))
    manageFolders = button(L("Manage Folders…"), owner, #selector(Attachment.openFolders), "folder")
    manageFolders.contentTintColor = .controlAccentColor
    emptyMessage.alignment = .center
    total = count
    super.init(
      contentRect: placement.frame, styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: false)
    colorSpace = .sRGB
    hidesOnDeactivate = false
    level = .floating
    hasShadow = true
    isOpaque = false
    backgroundColor = .clear
    collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
    let surface = PartnerSurface()
    surface.onPointerExit = { [weak owner] in owner?.resumeUpdates() }
    contentView = surface
    surface.wantsLayer = true
    surface.updateColors()
    surface.layer?.cornerCurve = .continuous
    surface.layer?.cornerRadius = 16
    surface.layer?.masksToBounds = true
    surface.addSubview(icon)
    surface.addSubview(heading)
    surface.addSubview(dismissButton)
    surface.addSubview(swapButton)
    surface.addSubview(scroll)
    surface.addSubview(scroll.rangeLabel)
    surface.addSubview(back)
    surface.addSubview(forward)
    if count == 0 {
      surface.addSubview(emptyMessage)
      surface.addSubview(manageFolders)
    }
    scroll.onScroll = { [weak self] in
      guard let self else { return }
      self.back.isEnabled = !self.scroll.atStart
      self.forward.isEnabled = !self.scroll.atEnd
    }
    setAccessibilityLabel(
      (host == .application || host == .save)
        ? L("Suggested Files") : L("QuickAttach · %@ suggestions", host.label))
    arrange(placement)
  }

  func showEmpty(_ message: String, preparing: Bool) {
    emptyMessage.stringValue = message
    manageFolders.isHidden = preparing
  }

  @objc private func previousPage() {
    scroll.move(to: ceil(scroll.position) - CGFloat(Placement.visibleCount))
  }
  @objc private func nextPage() {
    scroll.move(to: floor(scroll.position) + CGFloat(Placement.visibleCount))
  }
  @objc private func swapSide() {
    guard let layout, let alternate = layout.alternate else { return }
    swapped.toggle()
    setFrame(swapped ? alternate : layout.frame, display: true)
  }

  var isInteracting: Bool {
    buttons.contains {
      $0.trackingPress || $0.isHighlighted || $0.trackingMenu
        || (NSWorkspace.shared.isVoiceOverEnabled && $0.isAccessibilityFocused())
    }
  }

  // Keep the heading and file positions stable while the system is navigating.
  // Never present implementation steps or an unverified success to the user.
  func beginSelection(_ button: SelectButton) {
    show(nil)
    marked = button
    button.feedback = .pressed
  }

  func show(
    _ next: Selection?, for button: SelectButton? = nil, file: File? = nil,
    until: TimeInterval? = nil, onClear: (() -> Void)? = nil
  ) {
    clearNotice?.cancel()
    clearNotice = nil
    marked?.feedback = .idle
    marked = nil
    confirmation = nil
    let now = ProcessInfo.processInfo.systemUptime
    let expiry = until ?? now + (next?.confirmed == true ? 2.2 : 1.6)
    if let next, next.confirmed, let file { confirmation = (next, file, expiry) }
    notice = next
    if next == .verified {
      button?.feedback = .verified
      marked = button
    }
    updateHeader()
    guard next != nil else { return }
    if until == nil && isVisible && NSWorkspace.shared.isVoiceOverEnabled {
      NSAccessibility.post(
        element: self, notification: .announcementRequested,
        userInfo: [
          .announcement: heading.stringValue,
          .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
    let task = DispatchWorkItem { [weak self] in
      self?.show(nil)
      onClear?()
    }
    clearNotice = task
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, expiry - now), execute: task)
  }

  func reveal() {
    orderFrontRegardless()
  }

  #if QA_PREVIEW
    func checkNotices(_ name: String) {
      guard let view = contentView, let button = scroll.items[0] as? SelectButton else {
        fatalError()
      }
      for outcome in Selection.allCases {
        beginSelection(button)
        precondition(notice == nil && button.feedback == .pressed)
        show(outcome, for: button)
        precondition(button.feedback == (outcome == .verified ? .verified : .idle))
        precondition(heading.frame.minY >= 0 && heading.frame.maxY <= scroll.frame.minY)
        if outcome == .verified {
          capture(view, name + "-selected")
        } else if outcome == .navigated {
          precondition(heading.stringValue == L("Folder located"))
          precondition(!button.isAccessibilitySelected())
        } else {
          precondition(heading.stringValue == L("File not selected"))
          precondition(!button.isAccessibilitySelected())
        }
        show(nil)
        precondition(button.feedback == .idle && scroll.rangeLabel.isHidden == !scroll.canScroll)
      }
    }
    func checkLayout() {
      guard let layout, let view = contentView else { fatalError() }
      precondition(view.bounds.size == layout.frame.size)
      for item in [icon, heading, scroll.rangeLabel, dismissButton, swapButton, back, forward]
        as [NSView] where !item.isHidden
      {
        precondition(abs(item.frame.midY - Self.headerCenter) < 0.5)
      }
      #if !QA_PILOT
        if view.bounds.width >= 270 { precondition(heading.stringValue == L("Suggested Files")) }
      #endif
      let visible = view.subviews.filter { !$0.isHidden }
      for (index, child) in visible.enumerated() {
        precondition(view.bounds.contains(child.frame))
        precondition(!visible.prefix(index).contains { $0.frame.intersects(child.frame) })
      }
      for (index, view) in scroll.items {
        let button = view as! SelectButton
        precondition(button.tag == index && button.isEnabled)
        precondition(scroll.documentView!.bounds.contains(button.frame))
        precondition(!buttons.contains { $0 !== button && $0.frame.intersects(button.frame) })
      }
      if let alternate = layout.alternate {
        swapSide()
        precondition(frame == alternate)
        swapSide()
        precondition(frame == layout.frame)
      }
      if scroll.canScroll {
        precondition(!scroll.isShowing(total - 1))
        if layout.horizontal {
          nextPage()
          precondition(scroll.isShowing(Placement.visibleCount))
          previousPage()
          precondition(scroll.atStart)
        }
        scroll.reveal(total - 1)
        precondition(scroll.isShowing(total - 1) && scroll.items[total - 1] != nil)
        let counter = scroll.rangeLabel
        precondition(
          counter.cell!.cellSize.width <= counter.frame.width,
          "\(counter.stringValue) \(counter.cell!.cellSize) \(counter.frame)")
        scroll.move(to: 0)
      }
    }
  #endif

  // Keep the same controls, scroll offset and pinned file identities as the picker moves.
  func arrange(_ placement: Placement) {
    guard layout != placement else { return }
    let previous = layout
    layout = placement
    swapped = false
    if frame != placement.frame { setFrame(placement.frame, display: false) }
    if previous?.frame.size == placement.frame.size,
      (previous?.alternate == nil) == (placement.alternate == nil),
      previous?.horizontal == placement.horizontal
    {
      return
    }
    let w = placement.frame.width
    let h = placement.frame.height
    let horizontal = placement.horizontal
    let overlay = placement.alternate != nil
    let midY = Self.headerCenter
    let viewport = horizontal ? 50 : h - Placement.fixedHeight - 6
    scroll.isHidden = total == 0
    if total == 0 {
      let inset = max(0, (h - 98) / 3)
      emptyMessage.centerLine(x: 6, y: 52 + inset, width: w - 12)
      manageFolders.frame = CGRect(x: 6, y: 66 + inset, width: w - 12, height: 28)
    }
    scroll.arrange(
      frame: CGRect(x: 10, y: 40, width: w - 20, height: viewport), count: max(1, total),
      horizontal: horizontal, rowHeight: 50, gap: 6)
    swapButton.isHidden = !overlay
    let closeX = w - 38
    swapButton.frame = CGRect(x: closeX - 32, y: midY - 14, width: 30, height: 28)
    dismissButton.frame = CGRect(x: closeX, y: midY - 14, width: 30, height: 28)
    back.isHidden = !horizontal || !scroll.canScroll
    forward.isHidden = back.isHidden
    back.frame = CGRect(x: closeX - 66, y: midY - 14, width: 30, height: 28)
    forward.frame = CGRect(x: closeX - 33, y: midY - 14, width: 30, height: 28)
    updateHeader()
    contentView?.needsDisplay = true
  }
  private func updateHeader() {
    guard layout != nil else { return }
    let right =
      !back.isHidden
      ? back.frame.minX : (swapButton.isHidden ? dismissButton.frame.minX : swapButton.frame.minX)
    let narrow = right < 238
    // Keep enough space for the last page (96–100 / 100), including cell insets.
    let rangeWidth: CGFloat = narrow ? 74 : 80
    let midY = Self.headerCenter
    scroll.showsRange = notice == nil
    scroll.rangeLabel.font = .monospacedDigitSystemFont(
      ofSize: narrow ? 9.5 : 10.5, weight: .medium)
    scroll.rangeLabel.centerLine(x: right - rangeWidth, y: midY, width: rangeWidth)
    let end = scroll.rangeLabel.isHidden ? right : scroll.rangeLabel.frame.minX
    let columns = FileColumns(width: scroll.firstRowWidth)
    let iconX = scroll.frame.minX + columns.iconCenter
    let textX = scroll.frame.minX + columns.textStart - 2  // NSTextField cell inset
    icon.isHidden = notice == nil && end - textX < 100
    let symbol =
      notice == .navigated
      ? "folder.fill" : notice == .verified ? "checkmark.circle.fill" : "paperclip"
    icon.image = NSImage(
      systemSymbolName: symbol,
      accessibilityDescription: nil)
    icon.contentTintColor = notice?.confirmed == true ? .systemGreen : .systemTeal
    icon.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
    icon.frame = CGRect(x: iconX - 10, y: midY - 11, width: 20, height: 22)
    let start: CGFloat = icon.isHidden ? 15 : textX
    let width = end - start
    #if QA_PILOT
      let (title, shortTitle) = (L("Current Folder"), L("Recent"))
    #else
      let (title, shortTitle) = (L("Suggested Files"), L("Picks"))
    #endif
    heading.stringValue = notice?.title ?? title
    heading.maximumNumberOfLines = notice == nil ? 1 : 0
    heading.lineBreakMode = notice == nil ? .byTruncatingTail : .byWordWrapping
    heading.font = .systemFont(ofSize: notice == nil ? 14 : 13, weight: .semibold)
    if heading.intrinsicContentSize.width + 4 > width {
      if notice == nil {
        heading.font = .systemFont(ofSize: 12.5, weight: .semibold)
        if heading.intrinsicContentSize.width + 4 > width {
          heading.stringValue = shortTitle
          heading.font = .systemFont(ofSize: 13, weight: .semibold)
        }
      } else {
        heading.font = .systemFont(ofSize: 11.5, weight: .medium)
      }
    }
    heading.centerLine(x: start, y: midY, width: width)
    heading.toolTip = nil
  }

}
private final class Lease {
  private let lock = NSLock()
  private var live = true
  var valid: Bool {
    lock.lock()
    defer { lock.unlock() }
    return live
  }
  func cancel() {
    lock.lock()
    live = false
    lock.unlock()
  }
}
/// Main-thread state. Cross-process reads and mutations are serialized on a worker.
final class Attachment {
  private weak var owner: App?
  private let probe = Probe(),
    worker = DispatchQueue(label: "app.quickattach.picker", qos: .userInitiated)
  private var lease = Lease(), pid: pid_t = 0
  private let workflow = qa_picker_create()
  private var decision = QAPickerReply()
  private var generation: UInt64 { decision.revision }
  private var checking: Bool { decision.reading != 0 }
  private var busy: Bool { decision.choosing != 0 }
  deinit { qa_picker_destroy(workflow) }

  @discardableResult
  private func send(_ event: Int, _ fill: (inout QAPickerEvent) -> Void = { _ in }) -> QAPickerReply
  {
    var input = QAPickerEvent()
    input.event = UInt8(event)
    input.now = uptime
    fill(&input)
    decision = qa_picker_step(workflow, input)
    return decision
  }
  private var observer: AXObserver?
  private var tokens = [NSObjectProtocol]()
  private var timer: Timer?, watchdog: DispatchWorkItem?
  private var panel: PartnerPanel?
  private var current: SuggestionTarget?, suppressed: AXUIElement?
  private var pending: SuggestionTarget?
  private var followup: DispatchWorkItem?
  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private var rows = [Candidate]()
  // Suppress only the exact version that the current picker explicitly rejects.
  // Another open panel, another version, and the manual palette are independent.
  private var rejected = [String: File]()
  private func available(_ candidates: [Candidate]) -> [Candidate] {
    guard !rejected.isEmpty else { return candidates }
    rejected = rejected.filter { id, old in
      candidates.contains { $0.file.id == id && $0.file == old }
    }
    return candidates.filter { rejected[$0.file.id] == nil }
  }
  private var enabled = false
  var choosingFile: Bool {
    busy || decision.visible != 0 || decision.waiting != 0 || panel?.isVisible == true
  }
  init(_ owner: App) { self.owner = owner }
  func start() {
    guard !enabled else { return }
    enabled = true
    probe.diagnostics = owner?.diagnostics == true
    let center = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
      NSWorkspace.didWakeNotification, NSWorkspace.didTerminateApplicationNotification,
    ] {
      tokens.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
          guard let self else { return }
          if note.name == NSWorkspace.activeSpaceDidChangeNotification { self.hide() }
          self.sync(signal: true)
          if note.name != NSWorkspace.didTerminateApplicationNotification {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
              self?.recoverForeground()
            }
          }
        })
    }
    tokens.append(
      NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
      ) { [weak self] _ in
        self?.hide()
        self?.sync()
      })
    sync()
  }
  func stop() {
    enabled = false
    for token in tokens {
      NSWorkspace.shared.notificationCenter.removeObserver(token)
      NotificationCenter.default.removeObserver(token)
    }
    tokens = []
    detachObserver()
    hide()
    timer?.invalidate()
    timer = nil
    pid = 0
    suppressed = nil
  }
  func hide() {
    send(QA_HIDE)
    discardWindow()
  }
  private func discardWindow() {
    lease.cancel()
    lease = Lease()
    watchdog?.cancel()
    followup?.cancel()
    followup = nil
    pending = nil
    if current != nil {
      owner?.index.setVisible(false)
      probeLog("detached")
    }
    current = nil
    rows = []
    rejected.removeAll()
    panel?.orderOut(nil)
    panel = nil
    if owner?.previewedSuggestion != nil { owner?.closePreview() }
  }
  private var lastLog: String?
  private func probeLog(_ message: String) {
    guard message != lastLog else { return }
    lastLog = message
    owner?.logPicker(message)
  }
  private func detachObserver() {
    if let observer {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
    observer = nil
  }
  private func attachObserver(_ pid: pid_t) {
    let pointer = Unmanaged.passUnretained(self).toOpaque()
    var obs: AXObserver?
    guard
      AXObserverCreate(
        pid,
        { _, element, name, ptr in
          if let ptr {
            let attachment = Unmanaged<Attachment>.fromOpaque(ptr).takeUnretainedValue()
            if name as String == "AXUIElementDestroyed", let dismissed = attachment.suppressed,
              CFEqual(element, dismissed)
            {
              attachment.suppressed = nil
            }
            attachment.sync(signal: true)
          }
        }, &obs) == .success, let obs
    else { return }
    observer = obs
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
    worker.async {
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 0.15)
      for name in [
        "AXFocusedWindowChanged", "AXMainWindowChanged", "AXSheetCreated", "AXWindowCreated",
        "AXUIElementDestroyed",
        "AXMoved", "AXResized",
      ] {
        _ = AXObserverAddNotification(obs, app, name as CFString, pointer)
      }
    }
  }
  private func scheduleProbe(after delay: TimeInterval) {
    followup?.cancel()
    let revision = generation
    let task = DispatchWorkItem { [weak self] in
      guard let self, self.generation == revision, self.enabled else { return }
      self.followup = nil
      self.sync()
    }
    followup = task
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
  }

  fileprivate func resumeUpdates() {
    guard !busy, let owner, current != nil,
      !rows.elementsEqual(available(owner.latest), by: { $0.file == $1.file })
    else { return }
    sync()
  }

  private var foregroundProcess: pid_t {
    guard let front = NSWorkspace.shared.frontmostApplication,
      owner?.pickerScope.host(front) != nil, AXIsProcessTrusted()
    else { return 0 }
    return front.processIdentifier
  }

  // No AX traffic outside the selected scope. A missed workspace
  // notification cannot leave the observer permanently stopped at pid == 0.
  func recoverForeground() {
    guard enabled, foregroundProcess != pid || (pid != 0 && timer?.isValid != true) else { return }
    sync(signal: true)
  }

  func sync(signal: Bool = false) {
    guard enabled else { return }
    let next = foregroundProcess
    if next != pid {
      detachObserver()
      hide()
      pid = next
      timer?.invalidate()
      timer = nil
      if next != 0 {
        // Avoid waking the file scanner on every ordinary app switch.
        // A detected picker always reconciles the index below.
        if owner?.pickerScope != .allApps, owner?.cleared == false, owner?.latest.isEmpty == true {
          owner?.index.reconcile()
        }
        attachObserver(next)
      }
    }
    if pid != 0, timer?.isValid != true {
      let fallback = Timer(timeInterval: PickerTiming.fallback, repeats: true) { [weak self] _ in
        self?.sync()
      }
      RunLoop.main.add(fallback, forMode: .common)
      timer = fallback
    }
    guard pid != 0, let owner, owner.canShowSuggestions else {
      if choosingFile || checking || followup != nil { hide() }
      return
    }
    let nextStep = send(QA_POLL) { $0.signal = signal ? 1 : 0 }
    if nextStep.retry >= 0 { scheduleProbe(after: nextStep.retry) }
    guard Int(nextStep.action) == QA_PROBE else { return }
    followup?.cancel()
    followup = nil
    let revision = generation
    let process = pid
    let prior = current
    let knownFiles = owner.latest
    let token = lease
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, self.generation == revision, self.checking else { return }
      self.hide()
      self.probeLog("probe-timeout")
    }
    watchdog = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: timeout)
    worker.async { [weak self] in
      guard let self, token.valid else { return }
      let (target, transitioning) = autoreleasepool { () -> (SuggestionTarget?, Bool) in
        func read() -> (SuggestionTarget?, Bool) {
          guard let t = self.probe.target(process, forDisplay: true) else {
            return (nil, self.probe.transitioning)
          }
          guard t.eligible(attached: prior?.same(t) == true, knownFiles: knownFiles) else {
            return (nil, true)
          }
          return (t, false)
        }
        let sample = read()
        // A view change can momentarily remove the controls. Recheck once
        // before tearing down the visible panel and losing its scroll position.
        // A closed picker, nested sheet or foreground switch never waits.
        guard sample.1, prior != nil, token.valid else { return sample }
        Thread.sleep(forTimeInterval: PickerTiming.retries[0])
        return token.valid ? read() : (nil, false)
      }
      let closed = self.probe.noPanel
      DispatchQueue.main.async {
        guard self.generation == revision else { return }
        timeout.cancel()
        guard token.valid, AXIsProcessTrusted(), let owner = self.owner,
          owner.canShowSuggestions, self.foregroundProcess == process
        else {
          self.hide()
          return
        }
        self.receive(target, closed: closed, transitioning: transitioning, owner: owner)
      }
    }
  }

  // Only this adapter compares opaque system handles. The core coalesces
  // signals, requires a settled Safari sheet and invalidates obsolete work.
  private func receive(_ target: SuggestionTarget?, closed: Bool, transitioning: Bool, owner: App) {
    guard let target else {
      if closed { suppressed = nil }
      let step = send(QA_MISSING) { $0.transitioning = transitioning ? 1 : 0 }
      if step.detach != 0 { discardWindow() }
      if step.retry >= 0 { scheduleProbe(after: step.retry) }
      return
    }
    let count = owner.latest.count
    let same = (current ?? pending)?.same(target) == true
    let event: Int
    var layout: Placement?
    if target.host == .finder && !owner.canFollowFinder {
      event = QA_BLOCKED
    } else if let suppressed, CFEqual(suppressed, target.sheet) {
      event = QA_SUPPRESSED
    } else {
      suppressed = nil
      event = QA_TARGET
      if current == nil || !same { layout = placement(target, count: count) }
    }
    let step = send(event) {
      $0.same = same ? 1 : 0
      $0.safari = target.host == .safari ? 1 : 0
      $0.observed = target.observedAt
      $0.on_screen = layout != nil || (current != nil && same) ? 1 : 0
    }
    if step.detach != 0 { discardWindow() }
    if step.reconcile != 0 && !owner.cleared { owner.index.reconcile() }
    switch Int(step.action) {
    case QA_UPDATE: updateAttached(target, interacting: panel?.isInteracting == true)
    case QA_PREPARE:
      guard let layout else {
        hide()
        return
      }
      pending = target
      prepare(target.host, count: count, at: layout)
      probeLog("settling")
    case QA_PRESENT:
      guard let layout else {
        hide()
        return
      }
      pending = nil
      present(target, at: layout)
    default:
      if event == QA_TARGET && layout == nil { probeLog("off-screen") }
    }
    if step.retry >= 0, generation == step.revision { scheduleProbe(after: step.retry) }
  }

  private func updateAttached(_ target: SuggestionTarget, interacting: Bool) {
    guard let previous = current, let owner, !busy else { return }
    // File equality includes the version stamp. A same-name, same-size save
    // still needs fresh button bindings. Hover protects one row only.
    let latest = available(owner.latest)
    let incoming = panel?.scroll.following(latest, from: rows) ?? latest
    let changed = !rows.elementsEqual(incoming, by: { $0.file == $1.file })
    let refresh = changed && (!interacting || rows.isEmpty) && owner.previewedSuggestion == nil
    guard let placement = placement(target, count: refresh ? incoming.count : rows.count) else {
      hide()
      return
    }
    if refresh {
      present(target, at: placement, incoming: incoming)
      return
    }
    current = target
    if rows.isEmpty { panel?.showEmpty(emptyMessage(owner), preparing: owner.preparingFiles) }
    if previous.pane?.kind != target.pane?.kind { panel?.show(nil) }
    position(placement)
  }
  private func placement(_ target: SuggestionTarget, count: Int) -> Placement? {
    let screens = NSScreen.screens
    guard let primary = screens.first else { return nil }
    return Placement.suggestions(
      of: target.bounds, primaryHeight: primary.frame.height,
      visible: screens.map(\.visibleFrame), count: max(1, count),
      actionButtons: target.actionButtons)
  }
  private func position(_ placement: Placement) {
    guard let panel else { return }
    panel.arrange(placement)
    #if !QA_PREVIEW
      if !panel.isVisible || !panel.isOnActiveSpace {
        panel.reveal()
        probeLog("attached")
      }
    #endif
  }
  private func present(_ t: SuggestionTarget, at placement: Placement, incoming: [Candidate]? = nil)
  {
    guard let owner, owner.canShowSuggestions else { return }
    if t.host == .finder {
      guard owner.canFollowFinder else { return }
    } else {
      owner.yieldToFileDialog()
    }
    let anchor = current == nil ? nil : panel?.scroll.anchor(in: rows)
    let confirmation = current?.same(t) == true ? panel?.confirmation : nil
    if current == nil { owner.index.setVisible(true) }
    rows = incoming ?? available(owner.latest)
    current = t
    send(QA_PRESENTED)
    prepare(t.host, count: rows.count, at: placement)
    panel?.arrange(placement)
    if rows.isEmpty {
      panel?.showEmpty(emptyMessage(owner), preparing: owner.preparingFiles)
      position(placement)
      return
    }
    let labels = FolderLabels(rows)
    panel?.scroll.bind(position: anchor?.restored(in: rows) ?? 0) { [weak self, rows] index, _ in
      let button = SelectButton(title: "", target: self, action: #selector(Attachment.pick(_:)))
      button.tag = index
      button.configure(rows[index], folder: labels[rows[index].file])
      button.inspect = { [weak self] row, action in self?.inspect(row, action) }
      button.isEnabled = self?.busy == false
      return button
    }
    // An index refresh can replace every button while confirmation is still
    // visible. Preserve only the same file version and the original expiry.
    if let confirmation, confirmation.until > uptime,
      let index = rows.firstIndex(where: { $0.file == confirmation.file })
    {
      panel?.show(
        confirmation.result, for: panel?.scroll.items[index] as? SelectButton,
        file: confirmation.file, until: confirmation.until)
    } else {
      panel?.show(nil)
    }
    position(placement)
  }
  private func emptyMessage(_ app: App) -> String {
    if app.preparingFiles { return L("Finding files…") }
    if app.grants.isEmpty { return L("Choose your folders") }
    if !app.errors.isEmpty { return L("Check folder access") }
    if app.grants.allSatisfy({ !$0.enabled }) { return L("All folders are paused") }
    return L("No suggestions yet")
  }
  @objc fileprivate func openFolders() { owner?.preferences() }
  private func prepare(_ host: PickerHost, count: Int, at placement: Placement) {
    if panel?.host != host || panel?.total != count {
      panel?.orderOut(nil)
      panel = PartnerPanel(host: host, count: count, owner: self, placement: placement)
    }
  }
  @objc fileprivate func close() {
    suppressed = current?.sheet
    hide()
  }
  // A context menu can outlive a row refresh. Validate the original button
  // and its file stamp at action time, never the current occupant of its slot.
  private func boundFile(_ button: SelectButton) -> File? {
    guard !busy, button.isEnabled, current != nil, rows.indices.contains(button.tag),
      let owner, let panel, button.window === panel, panel.scroll.items[button.tag] === button
    else { return nil }
    let target = rows[button.tag].file
    guard PickerRules.eligible(target, grants: owner.grants) else { return nil }
    return target
  }
  private func inspect(_ button: SelectButton, _ action: SelectButton.Inspection) {
    guard let owner, let panel, let file = boundFile(button),
      owner.resolve(file, retain: action == .reveal)
    else { return }
    if owner.previewedSuggestion != nil { owner.closePreview() }
    switch action {
    case .preview: owner.previewFile(file, alongside: panel)
    case .reveal: owner.revealInFinder(file)
    }
  }
  // Finder owns its tabs and selection. Use the same native reveal action
  // as Return, without opening the document or asking for Automation access.
  private func revealFromFinder(_ file: File, in window: SuggestionTarget) {
    let token = lease
    worker.async { [weak self] in
      guard let self, token.valid,
        let fresh = PickerRules.stableVersion(of: file, valid: { token.valid }),
        let front = self.probe.target(window.pid), front.same(window)
      else { return }
      DispatchQueue.main.async {
        guard token.valid, self.current?.same(window) == true,
          self.foregroundProcess == window.pid, let owner = self.owner, owner.canFollowFinder,
          owner.resolve(fresh, retain: true)
        else { return }
        owner.revealInFinder(fresh)
      }
    }
  }

  @objc fileprivate func pick(_ button: SelectButton) {
    guard let current, let target = boundFile(button) else { return }
    if current.host == .finder {
      revealFromFinder(target, in: current)
      return
    }
    if target.temporary, owner?.resolve(target, retain: true) != true { return }
    if owner?.previewedSuggestion != nil { owner?.closePreview() }
    // Retire any in-flight observation before user navigation creates a nested sheet.
    let start = send(QA_CHOOSE)
    guard Int(start.action) == QA_START else { return }
    let token = lease
    let revision = start.revision
    watchdog?.cancel()
    for other in panel?.buttons ?? [] {
      other.isEnabled = false
    }
    panel?.beginSelection(button)
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, self.generation == revision, self.busy else { return }
      // Only an explicit dismissal suppresses the rest of this sheet.
      self.hide()
      self.probeLog("selection-timeout")
      self.sync()
    }
    watchdog = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 16, execute: timeout)
    worker.async { [weak self] in
      guard let self, token.valid else { return }
      let stable = PickerRules.stableVersion(of: target, valid: { token.valid })
      let outcome =
        stable.map {
          self.probe.choose($0, from: current, valid: { token.valid })
        } ?? .stale
      let changed = !target.valid()
      DispatchQueue.main.async { [weak self] in
        guard let self, self.generation == revision else { return }
        timeout.cancel()
        let step = self.send(QA_FINISH) {
          $0.changed = changed ? 1 : 0
          $0.verified = outcome == .verified ? 1 : 0
          $0.disallowed = outcome == .disallowed ? 1 : 0
          $0.stale = outcome == .stale ? 1 : 0
        }
        for other in self.panel?.buttons ?? [] {
          other.isEnabled = true
        }
        self.probeLog(String(describing: outcome))
        if step.reconcile != 0 { self.owner?.index.reconcile() }
        if Int(step.action) == QA_REJECT {
          self.panel?.show(nil)
          self.rejected[target.id] = target
          // Drop a vanished or disabled row immediately, before the next scan.
          // Never carry this click over to a replacement or the next row.
          self.updateAttached(current, interacting: false)
        } else if Int(step.action) == QA_CLEAR {
          self.panel?.show(nil)
        } else {
          let button = self.rows.firstIndex(where: { $0.file == stable })
            .flatMap { self.panel?.scroll.items[$0] as? SelectButton }
          self.panel?.show(outcome, for: button, file: stable) { [weak self] in
            self?.resumeUpdates()
          }
        }
        self.sync()
      }
    }
  }
}

#if QA_DISPLAY || QA_PREVIEW
  extension Attachment {
    #if QA_PREVIEW
      var previewScroll: FileScrollView? { panel?.scroll }
      func confirmFixture(_ button: SelectButton) {
        precondition(panel?.scroll.items[button.tag] === button)
        panel?.show(.verified, for: button, file: rows[button.tag].file)
      }
      func rejectFixture(_ file: File) {
        rejected[file.id] = file
      }
      func recheckFixture(interacting: Bool) -> [File] {
        guard let current else { return [] }
        updateAttached(current, interacting: interacting || panel?.isInteracting == true)
        guard let panel else { return [] }
        precondition(panel.total == rows.count)
        for button in panel.buttons {
          precondition(button.toolTip?.hasPrefix(rows[button.tag].file.url.path + "\n") == true)
        }
        if !interacting, let view = panel.contentView {
          view.layoutSubtreeIfNeeded()
          let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
          view.cacheDisplay(in: view.bounds, to: bitmap)
        }
        return rows.map(\.file)
      }
    #endif
    // Presentation-only benchmark. No AX reads, candidate actions or host input.
    func showFixture(
      on screen: NSScreen, host: PickerHost = .safari, layout: Placement? = nil,
      name: String = "suggestions"
    ) {
      let area = screen.visibleFrame
      let box = CGRect(
        x: area.midX - 440, y: NSScreen.screens[0].frame.height - area.midY - 224,
        width: 880, height: 448)
      let marker = AXUIElementCreateApplication(getpid())
      let t = SuggestionTarget(
        host: host, observedAt: uptime, pid: getpid(), sheet: marker, ok: marker,
        pane: PickerPane(kind: .list, container: marker), bounds: box)
      let count = owner?.latest.count ?? 0
      guard let layout = layout ?? placement(t, count: count) else {
        fatalError("The sample dialog is off screen")
      }
      if host == .safari { prepare(host, count: count, at: layout) }
      present(t, at: layout)
      #if QA_PREVIEW
        guard let panel, let view = panel.contentView else { fatalError() }
        precondition(panel.total == count)
        panel.checkLayout()
        capture(view, name)
        if name.hasPrefix("chrome-") { panel.checkNotices(name) }
      #else
        guard let panel, panel.isVisible, panel.screen == screen else {
          fatalError("The display has no room beside the sample dialog")
        }
        panel.ignoresMouseEvents = true
        panel.displayIfNeeded()
        CATransaction.flush()
      #endif
    }
  }
#endif
