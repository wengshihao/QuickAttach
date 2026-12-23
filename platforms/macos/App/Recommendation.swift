import AppKit
import Shared

// Native button tracking and VoiceOver, with one small drawing pass per row.
// Drawing text separately keeps both the source and file extension visible.
final class SelectButton: NSButton {
  private var name = "", source = "", sizeText = "", monogram = ""
  private var hovering = false
  private var tint = NSColor.systemTeal
  var verified = false {
    didSet { needsDisplay = true }
  }
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
        owner: self))
  }
  override func mouseEntered(with event: NSEvent) {
    hovering = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovering = false
    needsDisplay = true
  }

  func configure(_ row: Candidate, among rows: [Candidate]) {
    let file = row.file
    name = file.name
    source = pathLabel(file, among: rows) + " · " + age(row)
    sizeText = ByteCountFormatter.string(fromByteCount: file.stamp.size, countStyle: .file)
    let ext = file.url.pathExtension
    monogram = ext.isEmpty ? "FILE" : String(ext.prefix(4)).uppercased()
    tint = file.kind == "pdf" ? .systemRed : file.kind == "image" ? .systemTeal : .systemBlue
    isBordered = false
    setButtonType(.momentaryChange)
    setAccessibilityLabel(L("Select %@, %@, %@", name, source, sizeText))
    setAccessibilityHelp(L("Selects the file. You confirm the final choice."))
    toolTip = file.url.path + "\n" + L("Selects the file. You confirm the final choice.")
  }

  override func draw(_ dirtyRect: NSRect) {
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let ink = NSColor(
      srgbRed: dark ? 0.96 : 0.10, green: dark ? 0.97 : 0.12,
      blue: dark ? 0.98 : 0.15, alpha: isEnabled ? 1 : 0.55)
    let accent = verified ? NSColor.systemGreen : .controlAccentColor
    let highlight = isEnabled && (hovering || isHighlighted)
    let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
    (verified || highlight ? accent : ink).withAlphaComponent(
      isHighlighted ? 0.20 : (verified || highlight ? 0.12 : (dark ? 0.065 : 0.035))
    ).setFill()
    card.fill()
    if verified || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
      (verified ? accent : ink).withAlphaComponent(0.7).setStroke()
      card.stroke()
    }
    let badge = NSRect(x: 9, y: 10, width: 34, height: 30)
    tint.withAlphaComponent(isEnabled ? 0.13 : 0.05).setFill()
    NSBezierPath(roundedRect: badge, xRadius: 7, yRadius: 7).fill()
    func drawText(
      _ text: String, _ rect: NSRect, _ font: NSFont, _ color: NSColor,
      _ alignment: NSTextAlignment = .left
    ) {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingMiddle
      style.alignment = alignment
      (text as NSString).draw(
        in: rect,
        withAttributes: [
          .font: font, .foregroundColor: color, .paragraphStyle: style,
        ])
    }
    drawText(
      monogram, NSRect(x: 9, y: 19, width: 34, height: 14),
      .systemFont(ofSize: monogram.count > 3 ? 8.5 : 10, weight: .bold),
      tint.blended(withFraction: dark ? 0.30 : 0.23, of: ink) ?? ink, .center)
    let subtle = ink.withAlphaComponent(isEnabled ? 0.72 : 0.45)
    drawText(
      name, NSRect(x: 51, y: 6, width: bounds.width - 62, height: 19),
      .systemFont(ofSize: 13, weight: .medium), ink)
    let detailFont = NSFont.systemFont(ofSize: 11.5)
    let side = verified ? L("✓ Selected") : sizeText
    let sizeWidth = min(
      77, ceil((side as NSString).size(withAttributes: [.font: detailFont]).width) + 2)
    drawText(
      source, NSRect(x: 51, y: 27, width: bounds.width - 69 - sizeWidth, height: 17),
      detailFont, subtle)
    drawText(
      side, NSRect(x: bounds.width - 11 - sizeWidth, y: 27, width: sizeWidth, height: 17),
      detailFont, verified ? ink : subtle, .right)
  }
}
