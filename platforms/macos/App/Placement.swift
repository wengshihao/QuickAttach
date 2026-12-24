import Bridge
import CoreGraphics

extension QARect {
  fileprivate init(_ r: CGRect) {
    self.init(x: r.minX, y: r.minY, width: r.width, height: r.height)
  }
  fileprivate var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct Placement: Equatable {
  let frame: CGRect
  var horizontal = false
  var alternate: CGRect?
  private static let metrics = qa_panel_metrics()
  static let rowStep = CGFloat(metrics.step)
  static let visibleCount = metrics.visible
  static let fixedHeight = CGFloat(metrics.fixed)

  static func suggestions(
    of ax: CGRect, primaryHeight: CGFloat, visible: [CGRect], count total: Int,
    actionButtons: [CGRect] = []
  ) -> Placement? {
    // AX uses the primary display's top left. Normalize before calling the
    // portable layout engine, which uses the same axes as NSScreen.
    func appKit(_ r: CGRect) -> QARect {
      QARect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
    guard total > 0, !ax.isEmpty, !ax.isInfinite else { return nil }
    var panel = QAPanel()
    let ok = visible.map(QARect.init).withUnsafeBufferPointer { screens in
      actionButtons.map(appKit).withUnsafeBufferPointer { buttons in
        qa_place(
          appKit(ax), screens.baseAddress, screens.count, total,
          buttons.baseAddress, buttons.count, &panel)
      }
    }
    guard ok == 1 else { return nil }
    return Placement(
      frame: panel.frame.rect, horizontal: panel.horizontal != 0,
      alternate: panel.overlay == 0 ? nil : panel.alternate.rect)
  }
}
