import AppKit
import Shared

// A small set of vector icons shared by the picker, the palette and drag images.
// Never open a candidate to generate a preview while scrolling.
private enum Paper: CaseIterable {
  case pdf, image, spreadsheet, text, slides, media, archive, generic

  init(_ file: File) {
    if file.kind == "image" {
      self = .image
      return
    }
    switch file.url.pathExtension.lowercased() {
    case "pdf": self = .pdf
    case "xlsx", "xls", "xlsm", "csv", "numbers", "ods": self = .spreadsheet
    case "doc", "docx", "pages", "txt", "rtf", "md", "odt": self = .text
    case "ppt", "pptx", "key", "odp": self = .slides
    case "mp4", "mov", "m4v", "webm", "mkv": self = .media
    case "zip", "rar", "7z", "tar", "gz", "dmg": self = .archive
    default: self = .generic
    }
  }

  private var style: (NSColor, String?) {
    switch self {
    case .pdf: return (.systemRed, nil)
    case .image: return (.systemTeal, "photo.fill")
    case .spreadsheet: return (.systemGreen, "tablecells")
    case .text: return (.systemBlue, "text.alignleft")
    case .slides: return (.systemOrange, "chart.pie.fill")
    case .media: return (.systemIndigo, "play.fill")
    case .archive: return (.systemBrown, "archivebox.fill")
    case .generic: return (.systemGray, "ellipsis")
    }
  }

  static let images = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.makeIcon()) })

  private func makeIcon() -> NSImage {
    let (color, symbol) = style
    return NSImage(size: NSSize(width: 32, height: 36), flipped: true) { _ in
      let sheet = NSBezierPath()
      sheet.move(to: NSPoint(x: 8, y: 2))
      sheet.line(to: NSPoint(x: 20, y: 2))
      sheet.line(to: NSPoint(x: 29, y: 11))
      sheet.line(to: NSPoint(x: 29, y: 29))
      sheet.curve(
        to: .init(x: 24, y: 34), controlPoint1: .init(x: 29, y: 32),
        controlPoint2: .init(x: 27, y: 34))
      sheet.line(to: NSPoint(x: 8, y: 34))
      sheet.curve(
        to: .init(x: 3, y: 29), controlPoint1: .init(x: 5, y: 34), controlPoint2: .init(x: 3, y: 32)
      )
      sheet.line(to: NSPoint(x: 3, y: 7))
      sheet.curve(
        to: .init(x: 8, y: 2), controlPoint1: .init(x: 3, y: 4), controlPoint2: .init(x: 5, y: 2))
      sheet.close()
      let top = color.blended(withFraction: 0.20, of: .white) ?? color
      let bottom = color.blended(withFraction: 0.15, of: .black) ?? color
      NSGradient(starting: top, ending: bottom)?.draw(in: sheet, angle: 90)
      let fold = NSBezierPath()
      fold.move(to: .init(x: 20, y: 2))
      fold.line(to: .init(x: 20, y: 7))
      fold.curve(
        to: .init(x: 24, y: 11), controlPoint1: .init(x: 20, y: 10),
        controlPoint2: .init(x: 21, y: 11))
      fold.line(to: .init(x: 29, y: 11))
      fold.close()
      NSColor.white.withAlphaComponent(0.57).setFill()
      fold.fill()
      if let symbol {
        drawSymbol(symbol, center: NSPoint(x: 16, y: 22), size: 13, color: .white)
      } else {
        let attrs: [NSAttributedString.Key: Any] = [
          .font: NSFont.systemFont(ofSize: 9, weight: .heavy), .foregroundColor: NSColor.white,
        ]
        let text = "PDF" as NSString
        text.draw(
          at: NSPoint(x: 16 - text.size(withAttributes: attrs).width / 2, y: 16),
          withAttributes: attrs)
      }
      return true
    }
  }
}

private func drawSymbol(_ symbol: String, center: NSPoint, size: CGFloat, color: NSColor) {
  let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
    .applying(.init(paletteColors: [color]))
  guard
    let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(config)
  else { return }
  let rect = NSRect(
    x: center.x - image.size.width / 2, y: center.y - image.size.height / 2,
    width: image.size.width, height: image.size.height)
  image.draw(
    in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

// Coordinates are relative to a single file row. Panel headings use the
// same icon center and text column as the files below them.
struct FileColumns {
  let large: Bool
  let small: Bool
  let inset: CGFloat
  let scale: CGFloat
  var iconCenter: CGFloat { inset + 16 * scale }
  var textStart: CGFloat { inset + 32 * scale + (small ? 6 : 10) }

  init(width: CGFloat, large: Bool = false) {
    self.large = large
    small = width < 190
    inset = large ? 11 : small ? 5 : 8
    scale = large ? 1.125 : small ? 0.75 : 0.9375
  }
}

struct FileFace {
  enum State { case idle, selected, working, verified, warning }
  let icon: NSImage
  let name: String, folder: String, time: String, size: String, detail: String
  init(_ item: Candidate, folder: String) {
    icon = Paper.images[Paper(item.file)]!
    name = item.file.name
    self.folder = folder
    time = age(item, compact: true)
    size = ByteCountFormatter.string(fromByteCount: item.file.stamp.size, countStyle: .file)
    detail = folder + " · " + age(item)
  }

  func draw(in bounds: NSRect, state: State, hover: Bool, pressed: Bool = false) {
    let columns = FileColumns(width: bounds.width, large: bounds.height >= 60)
    let large = columns.large
    let accent: NSColor
    let mark: String?
    switch state {
    case .verified: (accent, mark) = (.systemGreen, "checkmark.circle")
    case .warning: (accent, mark) = (.systemOrange, "exclamationmark.triangle")
    case .working: (accent, mark) = (.controlAccentColor, "ellipsis.circle")
    case .selected: (accent, mark) = (.controlAccentColor, "checkmark.circle")
    case .idle: (accent, mark) = (.controlAccentColor, nil)
    }
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    if state != .idle || hover || pressed {
      let shape = NSBezierPath(
        roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
      accent.withAlphaComponent(pressed ? 0.20 : (state == .idle ? 0.075 : 0.12)).setFill()
      shape.fill()
      if contrast {
        NSColor.labelColor.setStroke()
        shape.stroke()
      }
    }
    let inset = columns.inset
    let scale = columns.scale
    icon.draw(
      in: CGRect(x: inset, y: bounds.midY - 18 * scale, width: 32 * scale, height: 36 * scale),
      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    let x = columns.textStart
    let right = bounds.width - inset - 2
    let available = right - x
    let nameFont = NSFont.systemFont(ofSize: large ? 14 : 13, weight: .medium)
    let font = NSFont.systemFont(ofSize: large ? 12 : 11.5)
    let subtle = NSColor.labelColor.withAlphaComponent(contrast ? 1 : 0.65)
    func width(_ text: String) -> CGFloat {
      ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
    func text(
      _ string: String, x: CGFloat, y: CGFloat, width: CGFloat, font: NSFont, color: NSColor,
      alignment: NSTextAlignment = .left
    ) {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingMiddle
      style.alignment = alignment
      (string as NSString).draw(
        in: NSRect(x: x, y: y, width: width, height: 19),
        withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }
    let center = bounds.midY
    text(
      name, x: x, y: center - (large ? 20 : 18), width: available - (mark == nil ? 0 : 22),
      font: nameFont, color: .labelColor)
    // Keep the distinguishing source visible. Remove whole fields instead of
    // cutting a date or size in half on narrow side panels.
    let y = center + (large ? 3 : 2)
    let prefix: CGFloat = columns.small ? 0 : 17
    let room = available - prefix
    let trail = width(time) + 2
    let showTime = width(folder) + trail + 8 <= room
    let timeColumn: CGFloat = large ? 94 : 61
    let sizeWidth = width(size) + 2
    let showSize =
      bounds.width >= 230 && trail + 8 <= timeColumn
      && width(folder) + 8 + sizeWidth + timeColumn <= room
    if prefix > 0 {
      drawSymbol(
        "folder", center: .init(x: x + 6, y: y + (large ? 7.5 : 7)), size: 10.5, color: subtle)
    }
    let reserved = showSize ? timeColumn + sizeWidth + 6 : (showTime ? trail + 6 : 0)
    text(folder, x: x + prefix, y: y, width: room - reserved, font: font, color: subtle)
    if showSize {
      text(
        size, x: right - timeColumn - sizeWidth, y: y, width: sizeWidth,
        font: font, color: subtle, alignment: .right)
    }
    if let mark {
      drawSymbol(
        mark, center: .init(x: right - 7, y: center - (large ? 11 : 10)), size: 13, color: accent)
    }
    if showTime {
      text(time, x: right - trail, y: y, width: trail, font: font, color: subtle, alignment: .right)
    }
  }
}
