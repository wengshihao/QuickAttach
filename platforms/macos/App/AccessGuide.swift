import AppKit
import ApplicationServices

/// Geometry only. The app doesn't have Accessibility access during this step.
/// WindowServer uses a top-left origin on the primary screen, AppKit a bottom-left one.
struct GuidePlacement {
  let frame: CGRect
  let arrow: String
  static let size = CGSize(width: 416, height: 72)

  static func place(settings: CGRect, primaryHeight: CGFloat, screens: [CGRect]) -> Self? {
    let box = CGRect(x: settings.minX, y: primaryHeight - settings.maxY,
                     width: settings.width, height: settings.height)
    func overlap(_ frame: CGRect) -> CGFloat {
      let area = frame.intersection(box)
      return area.isNull ? 0 : area.width * area.height
    }
    guard let screen = screens.max(by: { overlap($0) < overlap($1) }),
      overlap(screen) > 0, screen.width >= size.width, screen.height >= size.height
    else { return nil }
    let w = size.width, h = size.height, gap: CGFloat = 10
    let x = min(screen.maxX - w, max(screen.minX, floor(box.minX + box.width * 0.65 - w / 2)))
    func at(_ x: CGFloat, _ y: CGFloat, _ arrow: String) -> Self {
      Self(frame: CGRect(x: x, y: y, width: w, height: h), arrow: arrow)
    }
    if box.minY - gap - h >= screen.minY { return at(x, box.minY - gap - h, "arrow.up") }
    if box.maxY + gap + h <= screen.maxY { return at(x, box.maxY + gap, "arrow.down") }
    let y = max(screen.minY, min(screen.maxY - h, floor(box.midY - h / 2)))
    if box.maxX + gap + w <= screen.maxX { return at(box.maxX + gap, y, "arrow.left") }
    if box.minX - gap - w >= screen.minX { return at(box.minX - gap - w, y, "arrow.right") }
    // Keep the bottom controls available even in a maximized Settings window.
    let bottom = min(screen.maxY - h, max(screen.minY, box.minY) + 66)
    return at(x, bottom, "arrow.up")
  }
}

private final class AccessPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// One drag surface for the icon, instructions and empty space. Never use a
/// path discovered in Applications: it may belong to an older installation.
final class AccessStrip: NSView, NSDraggingSource {
  let bundleURL: URL
  private let icon: NSImage
  private let arrow = NSImageView()
  private lazy var closeButton = glyph(L("Dismiss Guide"), "xmark", self, #selector(dismiss))
  private var down: NSEvent?
  private(set) var dragging = false
  var onClose: (() -> Void)?
  var onEnd: (() -> Void)?
  var canDrag: (() -> Bool)?

  init(restoring: Bool) {
    let bundle = Bundle.main
    bundleURL = bundle.bundleURL.standardizedFileURL
    // Launch Services may still be generating an icon on first launch.
    let iconName = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String
    icon = iconName.flatMap { bundle.url(forResource: $0, withExtension: nil) }
      .flatMap { NSImage(contentsOf: $0) } ?? NSWorkspace.shared.icon(forFile: bundleURL.path)
    let size = GuidePlacement.size
    super.init(frame: CGRect(origin: .zero, size: size))
    wantsLayer = true
    layer?.cornerRadius = 18
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    layer?.borderWidth = 1
    updateColors()
    let handle = NSImageView(image: icon)
    handle.imageScaling = .scaleProportionallyUpOrDown
    place(handle, 12, 11, 50, 50)
    let title = L("Drag QuickAttach into the list")
    let hint: String
    if restoring {
      hint = L("Already on? Remove the old entry before dragging.")
    } else if #available(macOS 27, *) {
      hint = L("Turn it on in Device Control and Data Access.")
    } else {
      hint = L("Turn it on in Accessibility.")
    }
    let heading = label(title, 14, .semibold)
    let caption = label(hint, 12, .regular, .secondaryLabelColor)
    heading.centerLine(x: 70, y: 47, width: 294)
    caption.centerLine(x: 70, y: 26, width: 304)
    addSubview(heading)
    addSubview(caption)
    arrow.symbolConfiguration = .init(pointSize: 13, weight: .bold)
    arrow.contentTintColor = .controlAccentColor
    place(arrow, min(352, 75 + heading.intrinsicContentSize.width), 37, 18, 20)
    point("arrow.up")
    place(closeButton, 378, 21, 30, 30)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(title)
    setAccessibilityHelp(hint)
  }

  required init?(coder: NSCoder) { fatalError() }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }
  private func updateColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
      layer?.borderColor = NSColor.separatorColor.cgColor
    }
  }
  func point(_ direction: String) {
    arrow.image = NSImage(systemSymbolName: direction, accessibilityDescription: nil)
  }
  @objc private func dismiss() { onClose?() }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    return hit === closeButton || hit.isDescendant(of: closeButton) ? hit : self
  }
  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(CGRect(x: 0, y: 0, width: closeButton.frame.minX, height: bounds.height),
                  cursor: .openHand)
  }
  override func mouseDown(with event: NSEvent) {
    NSApp.preventWindowOrdering()
    down = event
  }
  override func mouseUp(with event: NSEvent) { down = nil }

  func dragItem(at point: CGPoint) -> NSDraggingItem? {
    guard bundleURL.isFileURL, bundleURL.pathExtension == "app",
      FileManager.default.fileExists(atPath: bundleURL.path) else { return nil }
    let item = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
    item.setDraggingFrame(CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44),
                          contents: icon)
    return item
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start = down, !dragging else { return }
    let p = start.locationInWindow
    guard hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) > 3 else { return }
    down = nil
    guard canDrag?() == true, let item = dragItem(at: convert(p, from: nil)) else { return }
    dragging = true
    window?.ignoresMouseEvents = true
    window?.alphaValue = 0.55
    let session = beginDraggingSession(with: [item], event: start, source: self)
    session.animatesToStartingPositionsOnCancelOrFail = true
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .link, .generic] : []
  }
  func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    window?.ignoresMouseEvents = false
    window?.alphaValue = 1
    dragging = false
    // The drop can precede Touch ID, a switch or cancellation. It never
    // proves authorization. Let AppKit finish the drag before hiding its source.
    DispatchQueue.main.async { [weak self] in self?.onEnd?() }
  }
}

final class AccessGuide {
  private weak var owner: App?
  private var timer: Timer?
  private var panel: AccessPanel?
  private var strip: AccessStrip?
  private var started: TimeInterval = 0
  private var lastSeen: TimeInterval?
  private var direction = ""
  private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
  var active: Bool { timer != nil || strip?.dragging == true }

  init(_ owner: App) { self.owner = owner }

  func begin() {
    guard strip?.dragging != true, let owner, owner.suggestionAccess.needsPermission else { return }
    stop()
    started = now
    let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.track() }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
    track()
  }
  func stop() {
    timer?.invalidate()
    timer = nil
    guard strip?.dragging != true else { return }
    panel?.orderOut(nil)
    panel = nil
    strip = nil
    direction = ""
    lastSeen = nil
  }

  private var settingsPID: pid_t? {
    guard let front = NSWorkspace.shared.frontmostApplication,
      front.bundleIdentifier == "com.apple.systempreferences" else { return nil }
    return front.processIdentifier
  }

  private func track() {
    guard timer != nil, let owner, owner.suggestionAccess.needsPermission, now - started < 150
    else { stop(); return }
    guard strip?.dragging != true else { return }
    if AXIsProcessTrusted() { owner.updateAccess(); return }
    guard let pid = settingsPID, let frame = Self.settingsFrame(pid),
      let primary = NSScreen.screens.first,
      let placement = GuidePlacement.place(
        settings: frame, primaryHeight: primary.frame.height,
        screens: NSScreen.screens.map(\.visibleFrame))
    else {
      panel?.orderOut(nil)
      // Allow time for the initial launch and for an authentication sheet.
      if now - (lastSeen ?? started) > (lastSeen == nil ? 10 : 2) { stop() }
      return
    }
    lastSeen = now
    if panel == nil {
      let view = AccessStrip(restoring: owner.suggestionAccess == .restore)
      view.onClose = { [weak self] in self?.stop() }
      view.canDrag = { [weak self] in
        self?.settingsPID == pid && self?.owner?.suggestionAccess.needsPermission == true
      }
      view.onEnd = { [weak self] in self?.track() }
      let window = AccessPanel(
        contentRect: placement.frame, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      window.level = .floating
      window.collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
      window.isReleasedWhenClosed = false
      window.hidesOnDeactivate = false
      window.isOpaque = false
      window.backgroundColor = .clear
      window.hasShadow = true
      window.contentView = view
      window.setAccessibilityLabel(L("QuickAttach access guide"))
      panel = window
      strip = view
    }
    if direction != placement.arrow {
      direction = placement.arrow
      strip?.point(direction)
    }
    if panel?.frame != placement.frame { panel?.setFrame(placement.frame, display: true) }
    if panel?.isVisible != true { panel?.orderFrontRegardless() }
  }

  // No screenshots, window names, or inspection of the permissions list.
  private static func settingsFrame(_ pid: pid_t) -> CGRect? {
    let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]]
    for entry in entries ?? [] {
      guard entry[kCGWindowOwnerPID as String] as? pid_t == pid,
        entry[kCGWindowLayer as String] as? Int == 0,
        let bounds = entry[kCGWindowBounds as String] as? [String: Any],
        let box = CGRect(dictionaryRepresentation: bounds as CFDictionary),
        box.width > 100, box.height > 100 else { continue }
      // A frontmost auxiliary window or file picker must not get covered.
      return box.width >= 540 && box.height >= 380 ? box : nil
    }
    return nil
  }
}
