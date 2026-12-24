import AppKit

/// Keep AppKit's tracking rectangle, keyboard support and overlay fades.
/// Only the ink is narrower; the full native knob remains draggable.
final class FileScroller: NSScroller {
  override class var isCompatibleWithOverlayScrollers: Bool { true }
  override var isOpaque: Bool { false }
  private var hoverArea: NSTrackingArea?
  private var hovering = false { didSet { needsDisplay = true } }
  private var held = false { didSet { needsDisplay = true } }

  static func install(in scroll: NSScrollView) {
    if !(scroll.verticalScroller is FileScroller) {
      scroll.verticalScroller = FileScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 100))
    }
    scroll.hasVerticalScroller = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(
      rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    hoverArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    hovering = true
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    hovering = false
  }

  override func trackKnob(with event: NSEvent) {
    held = true
    defer { held = false }
    super.trackKnob(with: event)
  }

  override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

  override func drawKnob() {
    let rect = rect(for: .knob)
    guard !rect.isEmpty else { return }
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let width: CGFloat = held || hovering || contrast ? 5 : 3
    let x = scrollerStyle == .overlay ? rect.maxX - width - 1 : round(rect.midX - width / 2)
    let bar = CGRect(
      x: max(rect.minX, x), y: rect.minY + 1,
      width: min(rect.width, width), height: max(1, rect.height - 2))
    let alpha: CGFloat = contrast ? 0.72 : held ? 0.55 : hovering ? 0.38 : 0.23
    NSColor.labelColor.withAlphaComponent(alpha).setFill()
    NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2).fill()
  }
}
