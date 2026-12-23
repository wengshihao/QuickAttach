import AppKit
import Carbon
import Shared
import UniformTypeIdentifiers

func label(
  _ text: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular,
  _ color: NSColor = .labelColor
) -> NSTextField {
  let f = NSTextField(labelWithString: text)
  f.font = .systemFont(ofSize: size, weight: weight)
  f.textColor = color
  f.lineBreakMode = .byTruncatingMiddle
  f.maximumNumberOfLines = 1
  return f
}
@discardableResult func button(
  _ text: String, _ target: AnyObject, _ action: Selector, _ icon: String? = nil
) -> NSButton {
  let b = NSButton(title: text, target: target, action: action)
  b.isBordered = false
  if let icon {
    b.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
    b.imagePosition = .imageLeading
    b.imageHugsTitle = true
  }
  b.setAccessibilityLabel(text)
  return b
}
func glyph(_ title: String, _ name: String, _ target: AnyObject, _ action: Selector) -> NSButton {
  let b = button(title, target, action, name)
  b.imagePosition = .imageOnly
  b.isBordered = false
  b.contentTintColor = .secondaryLabelColor
  b.toolTip = title
  return b
}
extension NSView {
  func place(_ v: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
    v.frame = CGRect(x: x, y: y, width: w, height: h)
    addSubview(v)
  }
  func reset() { subviews.forEach { $0.removeFromSuperview() } }
}
final class Glass: NSView {
  override var isFlipped: Bool { true }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
  }
  override var mouseDownCanMoveWindow: Bool { true }
  override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}
final class Palette: NSPanel {
  var keyHandler: ((NSEvent) -> Bool)?
  override var canBecomeKey: Bool { true }
  override func sendEvent(_ e: NSEvent) {
    if e.type == .keyDown && keyHandler?(e) == true { return }
    super.sendEvent(e)
  }
}
final class HotKey {
  private var handle: EventHotKeyRef?
  private var handler: EventHandlerRef?
  let perform: () -> Void
  static let keys = ["A", "D", "F", "J", "K", "P", "R", "S", "V", "X", "Z", "Space"]
  static let codes = [0, 2, 3, 38, 40, 35, 15, 1, 9, 7, 6, 49]
  init(_ perform: @escaping () -> Void) {
    self.perform = perform
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, ptr in
        guard let ptr else { return OSStatus(eventNotHandledErr) }
        Unmanaged<HotKey>.fromOpaque(ptr).takeUnretainedValue().perform()
        return noErr
      }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
  }
  func set(_ i: Int) -> Bool {
    if let handle {
      UnregisterEventHotKey(handle)
      self.handle = nil
    }
    guard Self.codes.indices.contains(i) else { return true }
    return RegisterEventHotKey(
      UInt32(Self.codes[i]), UInt32(optionKey | shiftKey),
      EventHotKeyID(signature: 0x5141_5454, id: 1), GetApplicationEventTarget(), 0, &handle)
      == noErr
  }
}
func pathLabel(_ f: File, among rows: [Candidate]) -> String {
  if f.temporary { return L("Pasted image · Temporary PNG") }
  let url = f.source.url
  let others = rows.map { $0.file.source.url }.filter { $0 != url }
  for i in 1...url.pathComponents.count {
    let suffix = url.pathComponents.suffix(i)
    if !others.contains(where: { $0.pathComponents.suffix(i) == suffix }) {
      return suffix.joined(separator: "/")
    }
  }
  return url.path
}
func age(_ row: Candidate) -> String {
  let d = Date(timeIntervalSince1970: Double(row.pick.recentAt) / 1000)
  let dt = Int(-d.timeIntervalSinceNow)
  let when: String
  switch dt {
  case ..<60: when = L("just now")
  case ..<3600: when = L("%ld min ago", dt / 60)
  case ..<86400: when = L("%ld hr ago", dt / 3600)
  default: when = d.formatted(.dateTime.month(.abbreviated).day().year())
  }
  return row.pick.reasons.contains("observed") ? L("Added %@", when) : L("Modified %@", when)
}
final class Row: NSView, NSDraggingSource {
  let item: Candidate
  let selected: Bool
  var choose: (() -> Void)?, authorize: (() -> Bool)?, finish: ((NSDragOperation) -> Void)?,
    preview: (() -> Void)?
  var hover = false, down: NSEvent?
  init(_ item: Candidate, _ selected: Bool, _ source: String, _ width: CGFloat) {
    self.item = item
    self.selected = selected
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: 60))
    let f = item.file
    let symbol =
      f.kind == "pdf" ? "doc.richtext.fill" : f.kind == "image" ? "photo.fill" : "doc.fill"
    let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
    icon.symbolConfiguration = .init(pointSize: 27, weight: .medium)
    icon.contentTintColor =
      f.kind == "pdf" ? .systemRed : f.kind == "image" ? .systemTeal : .systemBlue
    place(icon, 11, 10, 36, 40)
    let name = label(f.name, 14, .medium)
    let size = ByteCountFormatter.string(fromByteCount: f.stamp.size, countStyle: .file)
    let badge = label(size, 11, .regular, .secondaryLabelColor)
    badge.alignment = .right
    let info = source + "  ·  " + age(item)
    place(name, 56, 30, width - 142, 21)
    place(badge, width - 83, 31, 69, 17)
    place(label(info, 12, .regular, .secondaryLabelColor), 56, 9, width - 68, 18)
    toolTip = f.url.path + "\n" + L("Click to select, drag to copy, double-click to preview")
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(L("%@, %@, %@", f.name, info, size))
    setAccessibilitySelected(selected)
    setAccessibilityHelp(L("Press Space to preview or Return to show in Finder."))
  }
  required init?(coder: NSCoder) { fatalError() }
  override func accessibilityPerformPress() -> Bool {
    choose?()
    return true
  }
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach { removeTrackingArea($0) }
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self)
    )
  }
  override func mouseEntered(with event: NSEvent) {
    hover = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hover = false
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    let bg =
      selected
      ? NSColor.controlAccentColor.withAlphaComponent(0.15)
      : NSColor.labelColor.withAlphaComponent(hover ? 0.09 : 0.035)
    bg.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { down = event }
  override func mouseUp(with event: NSEvent) {
    guard down != nil else { return }
    down = nil
    guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    choose?()
    if event.clickCount == 2 { preview?() }
  }
  override func mouseDragged(with event: NSEvent) {
    guard let start = down else { return }
    let d = start.locationInWindow
    guard hypot(event.locationInWindow.x - d.x, event.locationInWindow.y - d.y) > 4
    else { return }
    down = nil
    guard authorize?() == true else { return }
    let drag = NSDraggingItem(pasteboardWriter: item.file.url as NSURL)
    let image =
      (subviews.first as? NSImageView)?.image ?? NSImage(size: NSSize(width: 32, height: 32))
    let point = convert(start.locationInWindow, from: nil)
    drag.setDraggingFrame(
      CGRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36), contents: image)
    let session = beginDraggingSession(with: [drag], event: start, source: self)
    session.animatesToStartingPositionsOnCancelOrFail = true
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation { .copy }
  func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    // AppKit can still reference the source view during endedAt. Tear down
    // the row only once the drag loop has unwound.
    let callback = finish
    DispatchQueue.main.async { callback?(operation) }
  }
}

// A monochrome template lets the system tint the menu item on both appearances.
func clipIcon() -> NSImage {
  let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
    let curve = NSBezierPath()
    curve.move(to: NSPoint(x: 6.6, y: 9.5))
    curve.line(to: NSPoint(x: 11.3, y: 14.2))
    curve.curve(
      to: NSPoint(x: 15.1, y: 10.4), controlPoint1: NSPoint(x: 14, y: 16.9),
      controlPoint2: NSPoint(x: 17.8, y: 13.1))
    curve.line(to: NSPoint(x: 8.1, y: 3.4))
    curve.curve(
      to: NSPoint(x: 2.5, y: 9), controlPoint1: NSPoint(x: 4.1, y: -0.6),
      controlPoint2: NSPoint(x: -1.5, y: 5))
    curve.line(to: NSPoint(x: 9.3, y: 15.8))
    curve.lineWidth = 1.5
    curve.lineCapStyle = .round
    curve.move(to: NSPoint(x: 6.6, y: 9.5))
    curve.line(to: NSPoint(x: 5.5, y: 8.4))
    curve.curve(
      to: NSPoint(x: 7.4, y: 6.5), controlPoint1: NSPoint(x: 4.1, y: 7),
      controlPoint2: NSPoint(x: 6, y: 5.1))
    curve.line(to: NSPoint(x: 12.4, y: 11.5))
    NSColor.black.setStroke()
    curve.stroke()
    return true
  }
  icon.isTemplate = true
  return icon
}
