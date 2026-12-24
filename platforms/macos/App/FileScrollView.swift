import AppKit
import Shared

private final class FileDocument: NSView {
  override var isFlipped: Bool { true }
}

/// A position is measured in rows, so the same file stays in view when
/// suggestions move between a column and a horizontal strip.
struct FileAnchor {
  let id: String
  let position: CGFloat

  func restored(in rows: [Candidate]) -> CGFloat {
    guard let index = rows.firstIndex(where: { $0.file.id == id }) else { return position }
    return CGFloat(index) + position - floor(position)
  }
}

final class FileScrollView: NSScrollView {
  private let document = FileDocument()
  private var build: ((Int, CGFloat) -> NSView)?
  private var step: CGFloat = 1
  private var height: CGFloat = 1
  private var gap: CGFloat = 0
  private var horizontal = false
  private var arranging = false
  private(set) var count = 0
  private(set) var items = [Int: NSView]()
  let rangeLabel = label("", 11, .medium, .secondaryLabelColor)
  var showsRange = true {
    didSet { rangeLabel.isHidden = !canScroll || !showsRange }
  }
  var onScroll: (() -> Void)?
  private var extent: CGFloat { horizontal ? contentSize.width : contentSize.height }
  private var length: CGFloat { horizontal ? document.frame.width : document.frame.height }
  private var offset: CGFloat { horizontal ? contentView.bounds.minX : contentView.bounds.minY }
  var position: CGFloat { max(0, offset / step) }
  var canScroll: Bool { length > extent + 0.5 }
  var atStart: Bool { offset < 0.5 }
  var atEnd: Bool { offset + extent >= length - 0.5 }

  init() {
    super.init(frame: .zero)
    drawsBackground = false
    automaticallyAdjustsContentInsets = false
    horizontalScrollElasticity = .none
    verticalScrollElasticity = .none
    documentView = document
    rangeLabel.alignment = .center
    rangeLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(updateRows), name: NSView.boundsDidChangeNotification,
      object: contentView)
  }
  required init?(coder: NSCoder) { fatalError() }

  func anchor(in rows: [Candidate]) -> FileAnchor? {
    let index = Int(position)
    guard !atStart, rows.indices.contains(index) else { return nil }
    return FileAnchor(id: rows[index].file.id, position: position)
  }

  func arrange(frame: CGRect, count: Int, horizontal: Bool, rowHeight: CGFloat, gap: CGFloat) {
    let old = position
    arranging = true
    self.horizontal = horizontal
    self.count = count
    self.height = rowHeight
    self.gap = gap
    self.frame = frame
    let totalHeight = CGFloat(count) * (rowHeight + gap) - gap
    hasVerticalScroller = !horizontal && totalHeight > frame.height
    // Horizontal paging controls share the header, keeping the cards full-height
    // even when the system is configured to always show scroll bars.
    let visible = CGFloat(max(1, min(count, Placement.visibleCount)))
    step = horizontal ? (contentSize.width + gap) / visible : rowHeight + gap
    document.frame = CGRect(
      x: 0, y: 0,
      width: horizontal ? ceil(CGFloat(count) * step - gap) : contentSize.width,
      height: horizontal ? rowHeight : totalHeight)
    for (i, item) in items { item.frame = rect(i) }
    arranging = false
    move(to: old)
  }

  // Allocate views only as they approach the viewport. Keep previously
  // visited controls bound for the lifetime of this snapshot, including
  // while a drag, accessibility action or browser request is in progress.
  func bind(position: CGFloat, build: @escaping (Int, CGFloat) -> NSView) {
    arranging = true
    self.build = build
    document.reset()
    items = [:]
    arranging = false
    move(to: position)
  }

  var firstRowWidth: CGFloat { rect(0).width }

  private func rect(_ index: Int) -> CGRect {
    let start = floor(CGFloat(index) * step)
    if horizontal {
      return CGRect(
        x: start, y: 0, width: floor(CGFloat(index + 1) * step) - start - gap, height: height)
    }
    return CGRect(x: 0, y: start, width: document.bounds.width, height: height)
  }

  @objc private func updateRows() {
    guard !arranging, count > 0, extent > 0 else { return }
    let first = min(count - 1, Int(position))
    let last = min(count - 1, max(first, Int((offset + extent - 1) / step)))
    rangeLabel.isHidden = !canScroll || !showsRange
    let range = first == last ? "\(first+1)" : "\(first+1)–\(last+1)"
    let label = "\(range) / \(count)"
    if rangeLabel.stringValue != label { rangeLabel.stringValue = label }
    onScroll?()
    guard let build else { return }
    let visible = max(0, first - 1)...min(count - 1, last + 1)
    let indexes = NSWorkspace.shared.isVoiceOverEnabled ? 0...(count - 1) : visible
    for i in indexes where items[i] == nil {
      let frame = rect(i)
      let item = build(i, frame.width)
      item.frame = frame
      items[i] = item
      document.addSubview(item)
    }
  }

  func move(to position: CGFloat) {
    let value = min(max(0, length - extent), max(0, position * step))
    let point = horizontal ? NSPoint(x: value, y: 0) : NSPoint(x: 0, y: value)
    contentView.scroll(to: point)
    reflectScrolledClipView(contentView)
    updateRows()
  }

  func reveal(_ index: Int) {
    guard (0..<count).contains(index) else { return }
    document.scrollToVisible(rect(index))
    updateRows()
  }

  func isShowing(_ index: Int) -> Bool {
    document.visibleRect.contains(rect(index))
  }

  override func scrollWheel(with event: NSEvent) {
    guard canScroll else { return }
    if !horizontal && event.hasPreciseScrollingDeltas {
      // Let AppKit handle native vertical swipes and momentum.
      super.scrollWheel(with: event)
      return
    }
    // A wheel notch advances whole files, even in a non-activating panel.
    // Horizontal strips also accept the vertical axis of a trackpad.
    let x = event.scrollingDeltaX
    let y = event.scrollingDeltaY
    let delta = horizontal && abs(x) > abs(y) ? x : y
    if delta != 0 { move(to: position - (event.hasPreciseScrollingDeltas ? delta / step : delta)) }
  }
}
