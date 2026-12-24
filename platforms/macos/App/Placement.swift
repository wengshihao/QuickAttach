import CoreGraphics

/// All rectangles passed in from Accessibility use a top-left origin on the
/// primary display. The returned panel is in AppKit's global coordinates.
struct Placement: Equatable {
  let frame: CGRect
  var horizontal = false
  var alternate: CGRect?
  private static let gap: CGFloat = 10
  static let rowStep: CGFloat = 56
  static let visibleCount = 5
  static let fixedHeight: CGFloat = 44  // Header and bottom inset, excluding last row gap.
  static let hintHeight: CGFloat = 32
  var hasFooter: Bool {
    !horizontal && frame.height >= Self.fixedHeight + Self.rowStep + Self.hintHeight
  }

  static func suggestions(
    of ax: CGRect, primaryHeight: CGFloat, visible: [CGRect], count total: Int,
    actionButtons: [CGRect] = []
  ) -> Placement? {
    func appKit(_ rect: CGRect) -> CGRect {
      CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
    let sheet = appKit(ax)
    func overlap(_ area: CGRect) -> CGFloat {
      let part = area.intersection(sheet)
      return part.isNull ? 0 : part.width * part.height
    }
    // A window may straddle displays or extend behind the Dock. Never split
    // suggestions between displays or attach to a completely offscreen sheet.
    let count = min(total, visibleCount)
    guard count > 0, !ax.isEmpty, !ax.isInfinite,
      let screen = visible.max(by: { overlap($0) < overlap($1) }),
      overlap(screen) > 0
    else { return nil }

    let left = sheet.minX - screen.minX
    let right = screen.maxX - sheet.maxX
    let below = sheet.minY - screen.minY
    let above = screen.maxY - sheet.maxY
    // Prefer the right near center. Follow the larger margin when moved.
    for onRight in right + 12 >= left ? [true, false] : [false, true] {
      let width = min(300, floor((onRight ? right : left) - gap))
      guard width >= 180 else { continue }
      let height = min(screen.height, CGFloat(count) * rowStep + fixedHeight + hintHeight)
      let x = onRight ? sheet.maxX + gap : sheet.minX - gap - width
      let y = min(screen.maxY - height, max(screen.minY, sheet.maxY - height))
      return Placement(frame: CGRect(x: x, y: y, width: width, height: height))
    }

    // A wide picker often leaves enough space for a single row of cards.
    let stripHeight: CGFloat = 98
    let stripWidth = min(screen.width, max(540, CGFloat(count) * 206 + 14))
    if max(above, below) >= stripHeight + gap,
      stripWidth >= max(540, CGFloat(count) * 154 + 14)
    {
      let x = min(screen.maxX - stripWidth, max(screen.minX, floor(sheet.midX - stripWidth / 2)))
      let y = below >= above ? sheet.minY - stripHeight - gap : sheet.maxY + gap
      return Placement(
        frame: CGRect(x: x, y: y, width: stripWidth, height: stripHeight), horizontal: true)
    }

    // Even a maximized picker gets a narrow, scrollable column. Reserve the
    // action area and toolbar and allow a one-click swap to uncover either edge.
    let inset = screen.insetBy(dx: 8, dy: 8)
    let width = min(208, inset.width)
    let natural = CGFloat(count) * rowStep + fixedHeight + hintHeight
    let minimum = min(rowStep + fixedHeight, inset.height)
    let controls = actionButtons.map(appKit).filter {
      $0.intersects(sheet) && $0.intersects(screen)
    }
    var bottom = max(inset.minY, sheet.minY + 88)
    var top = min(inset.maxY, sheet.maxY - 68)
    for control in controls {
      if control.midY < screen.midY {
        bottom = max(bottom, control.maxY + gap)
      } else {
        top = min(top, control.minY - gap)
      }
    }
    bottom = min(bottom, inset.maxY - minimum)
    top = max(top, bottom + minimum)
    // A hint must never displace the last usable file or cover the confirmation controls.
    let padding =
      fixedHeight + (top - bottom >= fixedHeight + rowStep + hintHeight ? hintHeight : 0)
    let slots = max(1, floor((top - bottom - padding) / rowStep))
    let height = min(natural, top - bottom, padding + slots * rowStep)
    let x1 = inset.minX
    let x2 = inset.maxX - width
    let nearLeft = left >= right
    let frame = CGRect(x: nearLeft ? x1 : x2, y: top - height, width: width, height: height)
    let other = CGRect(x: nearLeft ? x2 : x1, y: top - height, width: width, height: height)
    return Placement(frame: frame, alternate: other)
  }
}
