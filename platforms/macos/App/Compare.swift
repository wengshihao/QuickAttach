import AppKit
import Shared

extension App {
  var pair: (File, File)? {
    let rows = selected.map { [current[$0]] } ?? current
    for a in rows {
      if let g = a.pick.conflictGroup,
        let b = current.first(where: { $0.pick.conflictGroup == g && $0.file.id != a.file.id })
      {
        return (a.file, b.file)
      }
    }
    return nil
  }
  @objc func compare() {
    guard comparison == nil, preview == nil, let (a, b) = pair, resolve(a), resolve(b) else {
      return
    }
    if !defaults.bool(forKey: "compare") {
      let alert = NSAlert()
      alert.messageText = L("Compare PDFs on this Mac?")
      alert.informativeText = L(
        "QuickAttach reads the two files only when you compare them. You can turn off comparison in Settings."
      )
      alert.addButton(withTitle: L("Enable and Compare"))
      alert.addButton(withTitle: L("Cancel"))
      alert.beginSheetModal(for: panel) { r in
        if r == .alertFirstButtonReturn {
          defaults.set(true, forKey: "compare")
          self.compare()
        }
      }
      return
    }
    let win = CompareWindow(a, b, rows: current)
    comparison = win
    win.done = { [weak self] f, preview in
      guard let self else { return }
      self.comparison = nil
      if self.panel.isVisible && !self.session.isEmpty {
        self.panel.makeKeyAndOrderFront(nil)
        self.followManual()
        if let f, self.resolve(f), let i = self.current.firstIndex(where: { $0.file == f }) {
          self.select(i)
          if preview { self.peek() }
        }
      }
    }
    win.begin()
  }
}
final class CompareWindow: NSPanel, NSWindowDelegate {
  let files: [File], rows: [Candidate]
  let queue = DispatchQueue(label: "app.quickattach.diff", qos: .userInitiated)
  let op = BlockOperation()
  var done: ((File?, Bool) -> Void)?
  var peek = false
  var interior: NSButton!
  var choice: File?
  let titleLine = label(L("Comparing pages…"), 14, .semibold)
  let detailLine = label(L("Processing on this Mac"), 12, .regular, .secondaryLabelColor)
  let images = [NSImageView(), NSImageView()]
  var document: PDFPair?, summary: Digest?, number = 1
  var ticket = 0
  var nav = [NSButton]()
  init(_ l: File, _ r: File, rows: [Candidate]) {
    files = [l, r]
    self.rows = rows
    let b = NSScreen.main!.visibleFrame
    super.init(
      contentRect: CGRect(
        x: 0, y: 0, width: min(1160, b.width - 64), height: min(864, b.height - 86)),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    delegate = self
    title = L("Compare PDFs")
    isReleasedWhenClosed = false
    level = .floating
    hidesOnDeactivate = false
    let v = contentView!
    let w = v.bounds.width
    let h = v.bounds.height
    v.place(titleLine, 24, h - 42, w - 260, 24)
    v.place(detailLine, 24, h - 66, w - 48, 22)
    for i in 0..<2 {
      let x = CGFloat(i) * w / 2 + 20
      let name = label(pathLabel(files[i], among: rows) + "　/　" + files[i].name, 13, .medium)
      name.toolTip = files[i].url.path
      v.place(name, x, h - 105, w / 2 - 242, 24)
      let pick = button(L("Select File"), self, #selector(pick(_:)))
      pick.tag = i
      pick.toolTip = L("Select this file in QuickAttach without opening or sending it.")
      v.place(pick, x + w / 2 - 134, h - 109, 98, 32)
      let orig = button(L("View Original"), self, #selector(original(_:)))
      orig.tag = i
      v.place(orig, x + w / 2 - 231, h - 109, 98, 32)
      images[i].imageScaling = .scaleProportionallyUpOrDown
      images[i].setAccessibilityLabel(name.stringValue)
      v.place(images[i], x, 64, w / 2 - 40, h - 184)
    }
    for (i, t) in [L("First"), L("Previous"), L("Next"), L("Most Change")].enumerated() {
      let b = button(t, self, #selector(move(_:)))
      b.tag = i
      b.isEnabled = false
      nav.append(b)
      v.place(b, 18 + CGFloat(i) * 100, 15, 100, 34)
    }
    v.place(button(L("Back to List"), self, #selector(close)), w - 126, 15, 108, 34)
    interior = button(L("Ignore Margins"), self, #selector(inside))
    interior.toolTip = L(
      "Find the page with the largest changed area, excluding the top and bottom 15%.")
    interior.isHidden = true
    v.place(interior, w - 209, h - 56, 188, 34)
    center()
  }
  required init?(coder: NSCoder) { fatalError() }
  func begin() {
    makeKeyAndOrderFront(nil)
    let a = files[0]
    let b = files[1]
    let cancel = op
    queue.async { [weak self] in
      do {
        let doc = try PDFPair(a, b)
        let summary = try doc.compare { cancel.isCancelled }
        guard a.valid(), b.valid() else { throw PDFIssue.changed }
        DispatchQueue.main.async {
          guard let self, !cancel.isCancelled else { return }
          self.document = doc
          self.summary = summary
          self.page(summary.area ?? 1)
        }
      } catch { DispatchQueue.main.async { self?.fail(error) } }
    }
  }
  func fail(_ error: Error) {
    titleLine.stringValue =
      L("Comparison incomplete · ")
      + ((error as? PDFIssue).map { L($0.rawValue) } ?? L("Could not read file"))
    detailLine.stringValue = L("Preview either file or press Esc to go back.")
    interior.isHidden = true
    nav.forEach { $0.isEnabled = false }
    images.forEach { $0.image = nil }
    document = nil
    summary = nil
  }
  @objc func original(_ b: NSButton) {
    peek = true
    choice = files[b.tag]
    close()
  }
  @objc func pick(_ b: NSButton) {
    choice = files[b.tag]
    close()
  }
  @objc func inside() { if let n = summary?.interior { page(n) } }
  @objc func move(_ b: NSButton) { page([1, number - 1, number + 1, summary?.area ?? 1][b.tag]) }
  override func keyDown(with e: NSEvent) {
    switch e.keyCode {
    case 53: close()
    case 123: page(number - 1)
    case 124: page(number + 1)
    default: super.keyDown(with: e)
    }
  }
  func page(_ n: Int) {
    guard let document, let s = summary, n > 0, n <= s.count else { return }
    number = n
    ticket += 1
    let revision = ticket
    let cancel = op
    let targets = files
    queue.async { [weak self] in
      guard !cancel.isCancelled else { return }
      let result = try? document.images(n)
      let valid = targets.allSatisfy { $0.valid() }
      DispatchQueue.main.async {
        guard let self, !cancel.isCancelled, self.ticket == revision else { return }
        guard valid, let (a, b) = result else {
          self.fail(PDFIssue.changed)
          return
        }
        self.images[0].image = NSImage(cgImage: a, size: .zero)
        self.images[1].image = NSImage(cgImage: b, size: .zero)
        self.titleLine.stringValue =
          L("Page %ld of %ld  ·  ", n, s.count)
          + (s.identical
            ? L("Byte-for-byte match")
            : s.area == n ? L("Largest changed area") : L("Side by side"))
        self.detailLine.stringValue =
          s.identical
          ? L("Both files verified in full")
          : (s.area == nil
            ? L("The files differ, but no clear visual change was found.")
            : L(
              "All pages checked. Page %ld has the largest changed area. Review the original text.",
              s.area!))
        if let inner = s.interior, inner != s.area {
          self.interior.title = L("Ignore margins · p. %ld", inner)
          self.interior.isHidden = false
          self.interior.isEnabled = inner != n
          if inner == n {
            self.detailLine.stringValue = L(
              "This page changes most without the top and bottom 15%. Choose Most Change to compare full pages."
            )
          }
        }
        for i in 0..<4 {
          self.nav[i].isEnabled = [n > 1, n > 1, n < s.count, s.area != nil && s.area != n][i]
        }
      }
    }
  }
  func windowWillClose(_ notification: Notification) {
    op.cancel()
    done?(choice, peek)
  }
}
