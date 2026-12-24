import AppKit
import Shared

func capture(_ view: NSView, _ name: String) {}

func runBench(_ app: App) {
  _ = app.hot.set(-1)
  let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    .resolvingSymlinksInPath()
  let folder = base.appendingPathComponent("source", isDirectory: true)
  let fm = FileManager.default
  try! fm.createDirectory(at: folder, withIntermediateDirectories: false)
  app.grants = [Grant(folder)!]
  let root = app.grants[0].resolve()!
  let nested = root.url.appendingPathComponent("客户 A/2026/第四季度/财务/导出", isDirectory: true)
  try! fm.createDirectory(at: nested, withIntermediateDirectories: true)
  let book = nested.appendingPathComponent("项目预算.xlsx")
  func workbook(_ n: Int) -> Data {
    try! Data(contentsOf: base.appendingPathComponent("\(n).xlsx"))
  }
  try! workbook(0).write(to: book)
  try! fm.setAttributes(
    [.modificationDate: Date(timeIntervalSince1970: 50)], ofItemAtPath: book.path)
  for i in 1...5 {
    try! Data([1]).write(to: folder.appendingPathComponent("\(i).txt"))
  }
  // Keep the workbook outside the hot set in a realistic Downloads folder.
  let extra = Int(ProcessInfo.processInfo.environment["QA_BACKLOG"] ?? "1000")!
  let archive = folder.appendingPathComponent("历史资料", isDirectory: true)
  try! fm.createDirectory(at: archive, withIntermediateDirectories: false)
  for i in 0..<extra {
    let url = archive.appendingPathComponent("archive-\(i).txt")
    try! Data([0]).write(to: url)
    try! fm.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: url.path)
  }
  print("Files in source: \(extra + 6)")
  let update = app.index.update
  var step = 0
  var pinned = [File]()
  var finishedBurst = false
  let start = ProcessInfo.processInfo.systemUptime
  var savedAt = start
  app.index.update = { rows, errors, epoch, session, explicit in
    if step == 5 {
      let pointer = NSEvent.mouseLocation
      app.panel.setFrameOrigin(NSPoint(x: pointer.x - 60, y: pointer.y - 100))
    }
    update?(rows, errors, epoch, session, explicit)
    precondition(errors.isEmpty && !rows.contains { $0.file.name.hasPrefix("~$") })
    guard rows.count >= 5, let first = rows.first else { return }
    switch step {
    case 0:
      print("Initial index: \(Int((ProcessInfo.processInfo.systemUptime - start) * 1000)) ms")
      step = 1
      pinned = rows.map(\.file)
      precondition(!pinned.contains { $0.name == book.lastPathComponent })
      try! Data([0]).write(to: nested.appendingPathComponent("~$" + book.lastPathComponent))
      try! workbook(1).write(to: book, options: .atomic)
      savedAt = ProcessInfo.processInfo.systemUptime
      // Open before the two stable snapshots finish.
      app.attachment.showFixture(on: NSScreen.screens[0], host: .chrome)
      app.index.reconcile()
    case 1, 2, 3, 4:
      guard first.file.name == book.lastPathComponent, first.file != pinned.first else { return }
      if step == 3 && !finishedBurst {
        print("FAIL: intermediate workbook was published while writing")
        exit(1)
      }
      precondition(first.file.valid() && (try! Data(contentsOf: book)) == workbook(step % 3))
      precondition(first.file.source.isNested && first.file.source.rootKey == root.key)
      precondition(PickerRules.eligible(first.file, grants: app.grants))
      precondition(PickerRules.matches(book, file: first.file))
      precondition(DirectoryRoute(first.file)?.destination.path == nested.path)
      let delta = Int((ProcessInfo.processInfo.systemUptime - savedAt) * 1000)

      precondition(app.attachment.recheckFixture(interacting: true) == pinned)
      let displayed = app.attachment.recheckFixture(interacting: false)
      guard displayed == rows.map(\.file) else {
        print("FAIL: open Chrome suggestions still contain stale rows")
        exit(1)
      }
      let rendered = Int((ProcessInfo.processInfo.systemUptime - savedAt) * 1000)
      let label = ["", "save + open", "in-place", "burst", "busy folder"][step]
      print("\(label): index=\(delta) ms, offscreen=\(rendered) ms")
      if step == 1 {
        step = 2
        pinned = displayed
        let handle = try! FileHandle(forWritingTo: book)
        try! handle.write(contentsOf: workbook(2))
        try! handle.close()
        savedAt = ProcessInfo.processInfo.systemUptime
      } else if step == 2 {
        precondition(pinned[0].id == first.file.id && !pinned[0].valid())
        pinned = displayed
        step = 3
        for i in 0...3 {
          DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.045) {
            try! workbook(i % 3).write(to: book, options: .atomic)
            savedAt = ProcessInfo.processInfo.systemUptime
            finishedBurst = i == 3
          }
        }
      } else if step == 3 {
        pinned = displayed
        step = 4
        for i in 1...5 {
          try! Data([2]).write(to: folder.appendingPathComponent("\(i).txt"))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.018) {
          try! workbook(1).write(to: book, options: .atomic)
          savedAt = ProcessInfo.processInfo.systemUptime
        }
      } else {
        step = 5
        app.attachment.hide()
        // Moving away must release a pending update even without another
        // filesystem event. The manual window is invisible and never activated.
        app.session = "manual-test"
        app.refresh(followChanges: true)
        pinned = app.current.map(\.file)
        app.panel.alphaValue = 0
        app.panel.ignoresMouseEvents = true
        app.panel.orderBack(nil)
        try! workbook(2).write(to: book, options: .atomic)
        app.index.open(app.session)
      }
    case 5:
      guard first.file.name == book.lastPathComponent, first.file != pinned.first,
        session == app.session
      else { return }
      precondition(app.current.map(\.file) == pinned && app.dirty)
      app.panel.setFrameOrigin(NSPoint(x: NSEvent.mouseLocation.x + 80, y: 0))
      app.glass.onPointerExit?()
      precondition(app.current.map(\.file) == rows.map(\.file) && !app.dirty)
      app.panel.orderOut(nil)
      print("PASS: five-level workbook, exact route, excluded lock file, hover and refresh")
      step = 6
      app.grants[0].includesSubfolders = false
      precondition(!PickerRules.eligible(first.file, grants: app.grants))
      app.configure()
    case 6:
      precondition(rows.allSatisfy { !$0.file.source.isNested })
      step = 7
      app.grants[0].includesSubfolders = true
      app.configure()
    case 7:
      precondition(first.file.url.path == book.path)
      step = 8
      // Moving a pre-existing tree may only report the outer directory,
      // with no individual file events for the old workbook inside.
      let incoming = base.appendingPathComponent("Incoming", isDirectory: true)
      let sibling = incoming.appendingPathComponent("导出", isDirectory: true)
      try! fm.createDirectory(at: sibling, withIntermediateDirectories: true)
      let older = sibling.appendingPathComponent(book.lastPathComponent)
      try! workbook(1).write(to: older)
      try! fm.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: older.path)
      try! fm.moveItem(at: incoming, to: root.url.appendingPathComponent("客户 B", isDirectory: true))
    case 8:
      let copies = rows.filter { $0.file.name == book.lastPathComponent }
      guard copies.count == 2 else { return }
      precondition(first.file == copies[0].file && first.file.url.path != book.path)
      precondition(first.pick.reasons.contains("observed"))
      precondition(!PickerRules.matches(book, file: copies[0].file))
      precondition(Set(copies.map { pathLabel($0.file, among: rows) }).count == 2)
      pinned = [first.file]
      step = 9
      try! fm.moveItem(
        at: root.url.appendingPathComponent("客户 B", isDirectory: true),
        to: base.appendingPathComponent("Returned", isDirectory: true))
    case 9:
      guard first.file.url.path == book.path else { return }
      precondition(!pinned[0].valid() && !rows.contains { $0.file.id == pinned[0].id })
      print("PASS: scope toggle, moved subtree in/out, old mtime, distinct same-name workbooks")
      step = 10
      app.quit()
    default: break
    }
  }
  app.configure()
  DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
    print("FAIL: save check timed out in step", step)
    exit(2)
  }
}
