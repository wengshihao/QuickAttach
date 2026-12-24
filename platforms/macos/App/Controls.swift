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
// NSTextField places text at the top of an oversized frame. Size the line
// to its font before centering it against icons, keycaps and other controls.
extension NSTextField {
  func centerLine(x: CGFloat, y: CGFloat, width: CGFloat) {
    let h =
      cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: 60)).height
      ?? intrinsicContentSize.height
    frame = CGRect(x: x, y: y - h / 2, width: width, height: h)
  }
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
// Catch the end of a hover even when the pointer leaves through the header.
// Only track our own view, with no system-wide mouse monitor.
class PanelSurface: NSView {
  var onPointerExit: (() -> Void)? {
    didSet {
      if oldValue == nil && onPointerExit != nil {
        addTrackingArea(
          NSTrackingArea(
            rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self))
      }
    }
  }
  override func mouseExited(with event: NSEvent) { onPointerExit?() }
}
final class Glass: PanelSurface {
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
/// One suffix index per list, shared by visible and subsequently scrolled rows.
/// A folder counts only once, even when it contains several of the suggestions.
struct FolderLabels {
  private let names: [URL: String]
  init(_ rows: [Candidate]) {
    let urls = Set(rows.lazy.map { $0.file.source.url })
    var counts = [ArraySlice<String>: Int]()
    let folders = urls.map { ($0, $0.pathComponents) }
    for (_, parts) in folders {
      for i in parts.indices { counts[parts[i...], default: 0] += 1 }
    }
    var result = [URL: String]()
    for (url, parts) in folders {
      let unique = parts.indices.reversed().first { counts[parts[$0...]] == 1 }
      result[url] = unique.map { parts[$0...].joined(separator: "/") } ?? url.path
    }
    names = result
  }
  subscript(file: File) -> String {
    if file.temporary { return L("Pasted image · Temporary PNG") }
    return names[file.source.url] ?? file.source.url.path
  }
}

func pathLabel(_ f: File, among rows: [Candidate]) -> String {
  FolderLabels(rows)[f]
}
func age(_ row: Candidate, compact: Bool = false) -> String {
  let d = Date(timeIntervalSince1970: Double(row.pick.recentAt) / 1000)
  let dt = Int(-d.timeIntervalSinceNow)
  let when: String
  switch dt {
  case ..<60: when = L("just now")
  case ..<3600: when = compact ? L("%ldm ago", dt / 60) : L("%ld min ago", dt / 60)
  case ..<86400: when = compact ? L("%ldh ago", dt / 3600) : L("%ld hr ago", dt / 3600)
  default:
    if compact && Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) {
      return d.formatted(.dateTime.month(.abbreviated).day())
    }
    when = d.formatted(.dateTime.month(.abbreviated).day().year())
  }
  if compact { return when }
  return row.pick.reasons.contains("observed") ? L("Added %@", when) : L("Modified %@", when)
}
final class Row: NSView, NSDraggingSource {
  let item: Candidate
  private let face: FileFace
  override var isFlipped: Bool { true }
  let selected: Bool
  var choose: (() -> Void)?, authorize: (() -> Bool)?, finish: ((NSDragOperation) -> Void)?,
    preview: (() -> Void)?
  var actions: (() -> NSMenu?)?
  var released: (() -> Void)?
  var down: NSEvent?
  init(_ item: Candidate, _ selected: Bool, _ source: String, _ width: CGFloat) {
    face = FileFace(item, folder: source)
    self.item = item
    self.selected = selected
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: 60))
    let f = item.file
    toolTip = [
      f.url.path, face.detail + " · " + face.size,
      L("Click to select, drag to copy, double-click to preview"),
    ].joined(separator: "\n")
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(L("%@, %@, %@", f.name, face.detail, face.size))
    setAccessibilitySelected(selected)
    setAccessibilityHelp(L("Click to select, drag to copy, double-click to preview"))
  }
  required init?(coder: NSCoder) { fatalError() }
  override func accessibilityPerformPress() -> Bool {
    choose?()
    return true
  }
  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(visibleRect, cursor: .openHand)
  }
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
  var isHovered: Bool { (enclosingScrollView as? FileScrollView)?.hoveredItem === self }
  override func draw(_ dirtyRect: NSRect) {
    face.draw(in: bounds, state: selected ? .selected : .idle, hover: isHovered)
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func menu(for event: NSEvent) -> NSMenu? { actions?() }
  override func rightMouseDown(with event: NSEvent) {
    guard let menu = menu(for: event) else { return }
    NSMenu.popUpContextMenu(menu, with: event, for: self)
  }
  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) { rightMouseDown(with: event) } else { down = event }
  }
  override func mouseUp(with event: NSEvent) {
    guard down != nil else { return }
    down = nil
    defer { released?() }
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
    guard authorize?() == true else {
      released?()
      return
    }
    let drag = NSDraggingItem(pasteboardWriter: item.file.url as NSURL)
    let point = convert(start.locationInWindow, from: nil)
    drag.setDraggingFrame(
      CGRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36), contents: face.icon)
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
