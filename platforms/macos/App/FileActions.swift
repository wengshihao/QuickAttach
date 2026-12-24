import AppKit

// Use the same visual language for mouse gestures and keyboard shortcuts.
// The browser panel is never key, so its hint describes the context menu.
private final class GestureLabel: NSView {
  private let caption: NSAttributedString
  init(_ text: String, small: Bool = false) {
    caption = NSAttributedString(
      string: text,
      attributes: [
        .font: NSFont.systemFont(ofSize: small ? 10 : 11, weight: .medium),
        .foregroundColor: NSColor.secondaryLabelColor,
      ])
    let w = ceil(caption.size().width) + (small ? 7 : 10)
    super.init(frame: NSRect(x: 0, y: 0, width: w, height: 19))
    setAccessibilityElement(false)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func draw(_ dirtyRect: NSRect) {
    let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
    NSColor.labelColor.withAlphaComponent(0.06).setFill()
    shape.fill()
    NSColor.separatorColor.setStroke()
    shape.lineWidth = 0.5
    shape.stroke()
    // The Return glyph sits above the optical center of its line box.
    let center = bounds.midY - (caption.string == "↩" ? 1 : 0)
    caption.draw(
      at: NSPoint(
        x: bounds.midX - caption.size().width / 2,
        y: center - caption.size().height / 2))
  }
}

final class FileActionHint: NSView {
  func arrange(in rect: CGRect, divider: Bool) {
    frame = rect
    reset()
    let compact = rect.width < 210
    var gesture = GestureLabel(compact ? L("Right-click") : L("Right-click a file"), small: compact)
    let preview = label(L("Preview"), compact ? 11 : 11.5, .regular, .secondaryLabelColor)
    let finder = label(L("Finder"), compact ? 11 : 11.5, .regular, .secondaryLabelColor)
    func symbol(_ name: String) -> NSImageView {
      let icon = NSImageView()
      icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
      icon.symbolConfiguration = .init(pointSize: 11, weight: .medium)
      icon.contentTintColor = .secondaryLabelColor
      icon.frame.size = NSSize(width: 16, height: 18)
      return icon
    }
    preview.sizeToFit()
    finder.sizeToFit()
    if !compact && gesture.frame.width + preview.frame.width + finder.frame.width + 62 > rect.width
    {
      gesture = GestureLabel(L("Right-click"))
    }
    let expanded = label(L("Show in Finder"), 11.5, .regular, .secondaryLabelColor)
    if !compact
      && expanded.intrinsicContentSize.width + gesture.frame.width + preview.frame.width + 70
        <= rect.width
    {
      finder.stringValue = expanded.stringValue
      finder.sizeToFit()
    }
    let labels = gesture.frame.width + preview.frame.width + finder.frame.width
    let icons = labels + 62 <= rect.width
    var parts: [(NSView, CGFloat)] = [(gesture, 0)]
    if icons {
      parts += [(symbol("eye"), 10), (preview, 3), (symbol("folder"), 12), (finder, 3)]
    } else {
      let dot = label("·", 11, .regular, .secondaryLabelColor)
      dot.sizeToFit()
      parts += [(preview, 6), (dot, 2), (finder, 2)]
    }
    let width = parts.reduce(CGFloat.zero) { $0 + $1.0.frame.width + $1.1 }
    #if QA_PREVIEW
      precondition(
        width <= rect.width, "Action hint exceeds available width: \(width) / \(rect.width)")
    #endif
    // Share the outer file margins when there is room. Keep the whole
    // group centered in a horizontal strip.
    let extra = divider && icons ? max(0, (rect.width - 30 - width) / 2) : 0
    var x = (rect.width - width) / 2 - extra
    for (child, gap) in parts {
      if gap >= 10 { x += extra }
      child.frame.origin = CGPoint(x: x + gap, y: (rect.height - child.frame.height) / 2)
      addSubview(child)
      x = child.frame.maxX
    }
    if divider {
      let line = NSBox()
      line.boxType = .separator
      place(line, 10, rect.height - 1, rect.width - 20, 1)
    }
    toolTip = L("Right-click a file to preview it or show it in Finder.")
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(toolTip)
  }
}

// All toolbar items share a text style and centerline. Distribute the
// visible contents first, then expand the hit areas into the gaps.
final class FileActionButton: NSButton {
  private(set) var contentWidth: CGFloat = 0
  private var hovering = false { didSet { needsDisplay = true } }

  init(
    title: String?, icon: String?, key: String?, help: String, target: AnyObject, action: Selector,
    enabled: Bool
  ) {
    super.init(frame: .zero)
    isBordered = false
    setButtonType(.momentaryChange)
    self.target = target
    self.action = action
    toolTip = help
    setAccessibilityLabel(help)
    isEnabled = enabled
    let color: NSColor = action == #selector(App.compare) ? .controlAccentColor : .labelColor
    func append(_ v: NSView, gap: CGFloat) {
      if contentWidth > 0 { contentWidth += gap }
      v.frame.origin = CGPoint(x: contentWidth, y: (32 - v.frame.height) / 2)
      contentWidth = v.frame.maxX
      addSubview(v)
    }
    if let icon {
      let symbol = NSImageView()
      symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      symbol.symbolConfiguration = .init(pointSize: 13, weight: .regular)
      symbol.contentTintColor = title == nil ? .secondaryLabelColor : color
      symbol.frame.size = CGSize(width: 18, height: 20)
      append(symbol, gap: 0)
    }
    if let title {
      let caption = label(title, 12, .medium, color)
      caption.sizeToFit()
      append(caption, gap: 2)
    }
    if let key { append(GestureLabel(key), gap: 5) }
    if !enabled { alphaValue = 0.46 }
  }
  required init?(coder: NSCoder) { fatalError() }

  static func arrange(_ actions: [FileActionButton], in surface: NSView, centerY: CGFloat) {
    let total = actions.reduce(0) { $0 + $1.contentWidth }
    let free = surface.bounds.width - total
    let spaces = CGFloat(actions.count - 1)
    let inset = spaces == 0 ? free / 2 : max(0, min(24, (free - 9 * spaces) / 2))
    let gap = spaces == 0 ? 0 : (free - 2 * inset) / spaces
    let padding = min(9, gap / 2)
    var x = inset
    for action in actions {
      let w = action.contentWidth
      let origin = (x * 2).rounded() / 2
      let pad = min(padding, inset).rounded(.down)
      action.frame = CGRect(x: origin - pad, y: centerY - 16, width: w + 2 * pad, height: 32)
      for part in action.subviews { part.frame.origin.x += pad }
      surface.addSubview(action)
      x += w + gap
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func draw(_ dirtyRect: NSRect) {
    if isEnabled && (hovering || isHighlighted) {
      NSColor.controlAccentColor.withAlphaComponent(isHighlighted ? 0.15 : 0.075).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
  }
}
