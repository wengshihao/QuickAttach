import AppKit
import Bridge
import Shared

private func subfolderChecks(_ base: URL) throws {
  let fm = FileManager.default
  let path = base.appendingPathComponent("Tree", isDirectory: true)
  let branch = path.appendingPathComponent("客户", isDirectory: true)
  let leaf = branch.appendingPathComponent("Export", isDirectory: true)
  try fm.createDirectory(at: leaf, withIntermediateDirectories: true)
  try Data([1]).write(to: leaf.appendingPathComponent("Budget.xlsx"))
  try Data([2]).write(to: path.appendingPathComponent("Report.pdf"))
  let grant = Grant(path)!
  let root = grant.resolve()!
  let encoded = try JSONEncoder().encode(grant)
  let restored = try JSONDecoder().decode(Grant.self, from: encoded)
  precondition(restored.includesSubfolders)
  var old = try JSONSerialization.jsonObject(with: encoded) as! JSON
  old.removeValue(forKey: "subfolders")
  let legacy = try JSONDecoder().decode(
    Grant.self, from: JSONSerialization.data(withJSONObject: old))
  precondition(legacy.includesSubfolders && legacy.resolve() == root)
  var optedOut = legacy
  optedOut.enabled = false
  optedOut.includesSubfolders = false
  let disabled = try JSONDecoder().decode(Grant.self, from: JSONEncoder().encode(optedOut))
  precondition(!disabled.enabled && !disabled.includesSubfolders)
  for name in [".secret", "Document.app", "Photo.download"] {
    let skip = path.appendingPathComponent(name, isDirectory: true)
    try fm.createDirectory(at: skip, withIntermediateDirectories: false)
    try Data([3]).write(to: skip.appendingPathComponent("Private.txt"))
  }
  try fm.createSymbolicLink(at: path.appendingPathComponent("Outside"), withDestinationURL: base)
  try fm.createSymbolicLink(at: branch.appendingPathComponent("Loop"), withDestinationURL: path)
  let tree = FolderTree(root: root, otherRoots: [root.key])
  func files(_ scope: FolderTree, _ recursive: Bool) -> [File] {
    var result = [File]()
    let complete = scope.visit(root, recursive: recursive, cancelled: { false }) { parent, url, _ in
      result.append(File(source: parent, url: url)!)
    }
    precondition(complete)
    return result
  }
  let rows = files(tree, true)
  precondition(rows.map(\.name).sorted() == ["Budget.xlsx", "Report.pdf"])
  let book = rows.first { $0.name == "Budget.xlsx" }!
  precondition(files(tree, false).map(\.name) == ["Report.pdf"])
  precondition(PickerRules.eligible(book, grants: [grant]))
  precondition(PickerRules.eligible(book, grants: [legacy]))
  optedOut.enabled = true
  precondition(!PickerRules.eligible(book, grants: [optedOut]))
  precondition(tree.directory(at: book.source.url.path) == book.source)
  for suffix in ["/../", "/Outside", "/客户/Loop", "/.secret", "/Document.app", "-other"] {
    precondition(tree.directory(at: root.url.path + suffix) == nil)
  }
  var paused = Grant(branch)!
  paused.enabled = false
  precondition(!PickerRules.eligible(book, grants: [grant, paused]))
  let overlap = FolderTree(root: root, otherRoots: [root.key, paused.key])
  precondition(files(overlap, true).map(\.name) == ["Report.pdf"])
  precondition(overlap.directory(at: book.source.url.path) == nil)
  // The leaf and workbook still have the same identities behind this link.
  // The changed ancestor must invalidate the entire route.
  let moved = base.appendingPathComponent("Moved", isDirectory: true)
  try fm.moveItem(at: branch, to: moved)
  try fm.createSymbolicLink(at: branch, withDestinationURL: moved)
  precondition(Stamp.read(book.url) == book.stamp && !book.valid())
  precondition(!PickerRules.matches(book.url, file: book))
  precondition(files(tree, true).map(\.name) == ["Report.pdf"])
}

// Exercise identity and routing against real files without reading the user's sources.
// Exercise the Swift/C/Rust boundary with an in-memory dialog. A mismatch
// in any enum, callback or flag must fail before a host action is attempted.
private func workflowChecks() {
  let picker = qa_picker_create()!
  defer { qa_picker_destroy(picker) }
  func step(_ event: Int, verified: Bool = false) -> QAPickerReply {
    var e = QAPickerEvent()
    e.event = UInt8(event)
    e.now = 1
    e.observed = 1
    e.on_screen = 1
    e.verified = verified ? 1 : 0
    return qa_picker_step(picker, e)
  }
  precondition(Int(step(QA_POLL).action) == QA_PROBE)
  let visible = step(QA_TARGET)
  precondition(Int(visible.action) == QA_PRESENT && visible.visible == 1 && visible.reconcile == 1)
  let click = step(QA_CHOOSE)
  precondition(click.revision != visible.revision && Int(click.action) == QA_START)
  precondition(Int(step(QA_POLL).action) == QA_IGNORE)
  precondition(Int(step(QA_FINISH, verified: true).action) == QA_REPORT)
  precondition(step(QA_HIDE).detach == 1)
  final class Script {
    var steps: [(Int, Int)]
    init(_ steps: [(Int, Int)]) { self.steps = steps }
  }
  func check(_ host: Int, _ expected: Int, _ ops: [(Int, Int)]) {
    let script = Script(ops)
    let result = qa_choose(Int32(host), 0, Unmanaged.passUnretained(script).toOpaque(), {
      context, op, _, flag in
      let script = Unmanaged<Script>.fromOpaque(context!).takeUnretainedValue()
      let (action, answer) = script.steps.removeFirst()
      precondition(action == Int(op))
      if action == QA_REVALIDATE || action == QA_READBACK { precondition(flag == 1) }
      return Int32(answer)
    }, { 1 })
    precondition(script.steps.isEmpty && Int(result) == expected)
  }
  check(QA_BROWSER, QA_VERIFIED, [
    (QA_READY, QA_AVAILABLE), (QA_DIRECT, QA_ELSEWHERE), (QA_NAVIGATE, QA_CONFIRMED),
    (QA_SEARCH, QA_FOUND), (QA_REVALIDATE, QA_AVAILABLE), (QA_SELECT, QA_SELECTED),
    (QA_READBACK, QA_VISIBLE),
  ])
  check(QA_OPEN, QA_UNSUPPORTED, [(QA_READY, QA_MULTIPLE)])
  check(QA_SAVE, QA_NAVIGATED, [
    (QA_EXPAND, QA_PENDING), (QA_READY, QA_AVAILABLE), (QA_NAVIGATE, QA_CONFIRMED),
    (QA_CONFIRM_FOLDER, QA_CONFIRMED),
  ])
  check(QA_FINDER, QA_UNSUPPORTED, [])
}

private func pickerChecks(_ root: URL) throws {
  let fm = FileManager.default
  let base = root.resolvingSymlinksInPath()
  func fixture(_ component: String) throws -> (Grant, File) {
    let folder = base.appendingPathComponent(component, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let path = folder.appendingPathComponent("报价 单 721.pdf")
    try Data([1, 2, 3]).write(to: path, options: .withoutOverwriting)
    let grant = Grant(folder)!
    return (grant, File(source: grant.resolve()!, url: path)!)
  }
  let (download, a) = try fixture("Downloads")
  let (export, b) = try fixture("桌面 导出")
  let (deep, nested) = try fixture("桌面 导出/版本 3 #1")
  let route = DirectoryRoute(nested)!
  let baseIndex = route.index(of: base)!
  let target = deep.resolve()!.url
  precondition(route.folders[baseIndex + 1] == b.source.url)
  precondition(route.directoryKey(target, after: baseIndex + 1) == nested.source.key)
  precondition(route.directoryKey(target, after: baseIndex) == nil)
  precondition(route.directoryKey(a.source.url, after: baseIndex) == nil)
  precondition(route.directoryKey(b.url, after: baseIndex + 1) == nil)
  precondition(
    route.anchor(options: [("stale", base), ("other", b.source.url)])?.level == baseIndex + 1)
  precondition(route.anchor(options: [("桌面 导出", nil), ("桌面 导出", nil)]) == nil)
  precondition(route.anchor(options: [("桌面 导出", nil)])?.level == baseIndex + 1)
  // No text-only shortcut may override a contradictory URL. If the
  // destination itself isn't listed, prefer its nearest reachable ancestor.
  precondition(route.anchor(options: [("桌面 导出", a.source.url)]) == nil)
  precondition(route.anchor(options: [("other", base), ("桌面 导出", nil)])?.level == baseIndex + 1)
  let swapped = base.appendingPathComponent("原目录", isDirectory: true)
  try fm.moveItem(at: target, to: swapped)
  try fm.createDirectory(at: target, withIntermediateDirectories: false)
  precondition(route.directoryKey(target, after: baseIndex + 1) != nested.source.key)
  precondition(!nested.valid() && DirectoryRoute(nested) == nil)
  let hidden = base.appendingPathComponent(".private", isDirectory: true)
  try fm.createDirectory(at: hidden, withIntermediateDirectories: false)
  precondition(
    DirectoryRoute(destination: hidden, volume: base)!.directoryKey(hidden, after: 0) == nil)
  precondition(
    DirectoryRoute(destination: URL(string: "file:///tmp/safe/?other")!, volume: nil) == nil)
  precondition(
    DirectoryRoute(destination: URL(string: "file:///tmp/safe/#other")!, volume: nil) == nil)
  let link = base.appendingPathComponent("Link", isDirectory: true)
  try fm.createSymbolicLink(at: link, withDestinationURL: b.source.url)
  let linked = DirectoryRoute(destination: link, volume: base)!
  precondition(linked.directoryKey(link, after: 0) == nil)
  let package = base.appendingPathComponent("Doc.app", isDirectory: true)
  try fm.createDirectory(at: package, withIntermediateDirectories: false)
  let packaged = DirectoryRoute(destination: package, volume: base)!
  precondition(packaged.directoryKey(package, after: 0) == nil)
  precondition(DirectoryRoute(destination: URL(string: "file://other/share/")!, volume: nil) == nil)
  precondition(DirectoryRoute(destination: URL(fileURLWithPath: "/"), volume: nil) == nil)
  precondition(PickerHost(bundle: "com.google.Chrome", app: "Google Chrome.app") == .chrome)
  precondition(PickerHost(bundle: "com.apple.Safari", app: "Safari.app") == .safari)
  precondition(PickerHost(bundle: "com.google.Chrome.helper", app: "Google Chrome.app") == nil)
  precondition(PickerHost(bundle: "com.google.Chrome", app: "Safari.app") == nil)
  precondition(
    PickerHost(bundle: "com.google.Chrome", app: "Chrome 工作.app", executable: "Google Chrome")
      == .chrome)
  precondition(
    PickerHost(bundle: "com.google.Chrome.helper", app: "Chrome.app", executable: "Google Chrome")
      == nil)
  precondition(PickerPane.Kind(role: "AXList", identifier: "IconView") == .icons)
  precondition(PickerPane.Kind(role: "AXOutline", identifier: "ListView") == .list)
  precondition(PickerPane.Kind(role: "AXBrowser", identifier: "ColumnView") == .columns)
  precondition(PickerPane.Kind(role: "AXOutline", identifier: "Sidebar") == nil)
  precondition(PickerPane.Kind(role: "AXList", identifier: "ColumnView") == nil)
  precondition(PickerPane.Kind(role: "AXWebArea", identifier: "IconView") == nil)
  // Both file and folder panels can expose a focused list and disabled OK.
  // Their second read must come after the complete safety interval.
  let deadline = PickerTiming.deadline(.safari, observedAt: 10)
  precondition(deadline == 10.32 && PickerTiming.deadline(.chrome, observedAt: 10) == 10)
  precondition(PickerTiming.retries.reduce(0, +) < PickerTiming.fallback)
  precondition(PickerHost.chrome.accepts(title: "打开", prompt: false))
  precondition(PickerHost.chrome.accepts(title: "  Open…\n", prompt: false))
  precondition(PickerHost.chrome.accepts(title: "開く", prompt: false))
  precondition(PickerHost.chrome.accepts(title: "Öffnen", prompt: false))
  precondition(!PickerHost.chrome.accepts(title: "Open Folder", prompt: false))
  precondition(!PickerHost.chrome.accepts(title: "Choose", prompt: false))
  precondition(!PickerHost.chrome.accepts(title: "上传", prompt: true))
  precondition(!PickerHost.chrome.accepts(title: "保存", prompt: false))
  precondition(PickerHost.safari.accepts(title: "上传", prompt: true))
  precondition(PickerHost.uploadPrompt(" Choose Files\nto Upload: "))
  precondition(PickerHost.uploadPrompt("選取檔案來上傳"))
  precondition(!PickerHost.uploadPrompt("Choose a Folder to Upload"))
  precondition(!PickerHost.uploadPrompt("Save File"))
  precondition(!PickerHost.safari.accepts(title: "上传", prompt: false))
  precondition(!PickerHost.safari.accepts(title: "打开", prompt: true))
  precondition(!PickerHost.canAttach(confirmEnabled: true, alreadyAttached: false))
  precondition(!PickerHost.canAttach(confirmEnabled: nil, alreadyAttached: false))
  precondition(PickerHost.canAttach(confirmEnabled: false, alreadyAttached: false))
  precondition(!PickerHost.canAttach(confirmEnabled: true, alreadyAttached: true))
  precondition(!PickerHost.canAttach(confirmEnabled: nil, alreadyAttached: true))
  precondition(
    PickerHost.canAttach(confirmEnabled: true, alreadyAttached: true, hasSelection: true))
  precondition(
    !PickerHost.canAttach(confirmEnabled: true, alreadyAttached: false, hasSelection: true))
  precondition(
    PickerHost.canAttach(
      confirmEnabled: true, alreadyAttached: false, hasSelection: true, verifiedFile: true))
  precondition(
    !PickerHost.canAttach(
      confirmEnabled: nil, alreadyAttached: false, hasSelection: true, verifiedFile: true))
  precondition(FolderRoute.forDirectory(SourcePreset.downloads.folder!) == .downloads)
  precondition(FolderRoute.forDirectory(SourcePreset.desktop.folder!) == .desktop)
  precondition(FolderRoute.forDirectory(a.source.url) == .custom)
  precondition(FolderRoute.forDirectory(b.source.url) == .custom)
  func direct(_ folder: URL, options: [(String, URL?)]) -> Int? {
    let path = DirectoryRoute(destination: folder, volume: nil)!
    guard let entry = path.anchor(options: options), entry.level == path.folders.count - 1
    else { return nil }
    return entry.row
  }
  let menu: [(String, URL?)] = [("桌面", nil), ("下载", nil), ("桌面 导出", nil)]
  precondition(direct(SourcePreset.downloads.folder!, options: menu) == 1)
  precondition(direct(SourcePreset.desktop.folder!, options: menu) == 0)
  precondition(direct(a.source.url, options: menu) == nil)
  precondition(direct(b.source.url, options: menu) == 2)
  precondition(direct(b.source.url, options: menu + menu) == nil)
  precondition(direct(b.source.url, options: [("桌面 导出", a.source.url)]) == nil)
  precondition(
    direct(b.source.url, options: menu + [("Other", b.source.url)]) == 3)
  let folder = PickerRules.directory(b)!
  precondition(folder == b.source.url.path + "/" && !folder.contains(b.name))
  let figures = b.source.url.appendingPathComponent("figures", isDirectory: true)
  let old = figures.appendingPathComponent("old", isDirectory: true)
  let other = b.source.url.appendingPathComponent("fig", isDirectory: true)
  precondition(route.commonAncestor(of: old) == baseIndex + 1)
  precondition(route.commonAncestor(of: a.source.url) == baseIndex)
  precondition(DirectoryRoute.restoredSelection(figures, prior: nil, origin: old, parent: b.source.url))
  precondition(DirectoryRoute.restoredSelection(b.url, prior: b.url, origin: b.source.url, parent: b.source.url))
  precondition(!DirectoryRoute.restoredSelection(other, prior: nil, origin: old, parent: b.source.url))
  precondition(!DirectoryRoute.restoredSelection(b.url, prior: a.url, origin: old, parent: b.source.url))
  precondition(!DirectoryRoute.restoredSelection(old, prior: nil, origin: old, parent: b.source.url))
  let (_, control) = try fixture("line\nbreak")
  precondition(PickerRules.directory(control) == nil)
  precondition(a.name == b.name && a.id != b.id)
  precondition(PickerRules.matches(a.url, file: a) && PickerRules.matches(b.url, file: b))
  precondition(!PickerRules.matches(b.url, file: a) && !PickerRules.matches(a.url, file: b))
  precondition(!PickerRules.matches(b.source.url, file: b))
  precondition(
    !PickerRules.matches(URL(string: "file://server" + b.url.absoluteString.dropFirst(7))!, file: b)
  )
  precondition(PickerRules.eligible(b, grants: [download, export]))
  precondition(!PickerRules.eligible(b, grants: [download]))
  var revoked = export
  revoked.enabled = false
  precondition(!PickerRules.eligible(b, grants: [revoked]))
  revoked.enabled = true
  revoked.key = download.key
  precondition(!PickerRules.eligible(b, grants: [revoked]))
  try Data([1, 2, 3]).write(to: b.url, options: .atomic)
  precondition(!PickerRules.matches(b.url, file: b) && PickerRules.directory(b) == nil)
  precondition(a.valid())
}

// A real run loop and file events, with an isolated pasteboard and no interaction with other apps.
func runSmoke(_ app: App) {
  let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
  let source = folder.appendingPathComponent("source", isDirectory: true)
  let fm = FileManager.default
  try! fm.createDirectory(at: source, withIntermediateDirectories: true)
  let old = source.appendingPathComponent("A.txt")
  let new = source.appendingPathComponent("B.txt")
  try! Data([0]).write(to: old)
  app.grants = [Grant(source)!]
  let pb = NSPasteboard.withUniqueName()
  pb.setString("fixture", forType: .string)
  let fn = app.index.update
  var step = 0
  var original: File?
  func pass(_ text: String) {
    print("PASS", text)
    fflush(stdout)
  }
  let screens = [
    CGRect(x: 0, y: 30, width: 1870, height: 1020),
    CGRect(x: -1728, y: 0, width: 1728, height: 1090),
  ]
  func place(_ frame: CGRect) -> CGRect? {
    Placement.suggestions(
      of: frame, primaryHeight: 1080, visible: screens, count: 3
    )?.frame
  }
  let sheet = CGRect(x: 495, y: 331, width: 880, height: 448)
  precondition(place(sheet) == CGRect(x: 1385, y: 537, width: 300, height: 212))
  precondition(place(sheet.offsetBy(dx: 125, dy: 0))!.minX == sheet.maxX + 135)
  let maximized = Placement.suggestions(
    of: CGRect(x: 0, y: 30, width: 1870, height: 1020), primaryHeight: 1080, visible: screens,
    count: 6)!
  precondition(maximized.frame.maxX == 1862 && maximized.alternate?.minX == 8)
  precondition(place(sheet.offsetBy(dx: -1650, dy: -50))!.maxX < 0)
  precondition(place(sheet.offsetBy(dx: 490, dy: 0))!.maxX < sheet.minX + 490)
  precondition(place(CGRect(x: -80, y: 100, width: 880, height: 448))!.minX == 810)
  precondition(place(CGRect(x: -800, y: 100, width: 880, height: 448))!.maxX == -810)
  precondition(place(CGRect(x: 5, y: 50, width: 1860, height: 980))!.minY > 138)
  precondition(place(CGRect(x: 50, y: 50, width: 100, height: 80))!.minX == 160)
  precondition(place(.zero) == nil && place(sheet.offsetBy(dx: 2000, dy: 0)) == nil)
  precondition(place(CGRect(x: 50, y: 40, width: 1800, height: 400))!.maxY < 640)
  precondition(place(CGRect(x: 50, y: 600, width: 1800, height: 400))!.minY > 480)
  // Keep the panel visible through side, strip and overlay transitions, even
  // when the native picker extends beyond the laptop's usable area.
  let laptop = CGRect(x: 0, y: 60, width: 1280, height: 700)
  for count in [1, 2, 3, 4, 5, 6, Catalog.recentLimit] {
    for width: CGFloat in [600, 880, 900, 901, 1100, 1280, 1400] {
      for height: CGFloat in [448, 484, 485, 700, 800] {
        for offset: CGFloat in [-100, 0, 100] {
          let ax = CGRect(
            x: 640 - width / 2 + offset, y: 390 - height / 2, width: width, height: height)
          let controls = [ax.maxX - 240, ax.maxX - 120].map {
            CGRect(x: $0, y: ax.maxY - 54, width: 104, height: 32)
          }
          let layout = Placement.suggestions(
            of: ax, primaryHeight: 800, visible: [laptop], count: count, actionButtons: controls)!
          for panel in [layout.frame, layout.alternate].compactMap({ $0 }) {
            precondition(laptop.contains(panel))
            let box = CGRect(
              x: panel.minX, y: 800 - panel.maxY, width: panel.width, height: panel.height)
            precondition(!controls.contains(where: { $0.intersects(box) }))
            precondition(!ax.intersects(box) || layout.alternate != nil)
            if width == 600 {
              precondition(offset > 0 ? box.maxX < ax.minX : box.minX > ax.maxX)
            }
          }
        }
      }
    }
  }
  pass("AX placement, four edges, overlay, straddling displays and offscreen rejection")
  try! subfolderChecks(folder)
  pass(
    "Scope migration, paused subtree, hidden folders, packages, link loops and replaced ancestor")
  workflowChecks()
  pass("Rust picker lifecycle, cross-directory readback and folder-only Save through the native bridge")
  try! pickerChecks(folder)
  pass(
    "Safari / Chrome gates, directory picker rejection, deep routes, duplicate anchors, links and packages"
  )
  pass("system vs custom routes, exact folder, homonyms, replaced file, removed and paused sources")
  app.index.update = { rows, errors, e, origin, p in
    fn?(rows, errors, e, origin, p)
    if !errors.isEmpty {
      print("FAIL source")
      exit(1)
    }
    switch step {
    case 0 where rows.count == 1:
      step = 1
      app.show()
      app.importImage(pb)
      precondition(app.message == L("No image on the clipboard"))
      pass("empty image request, first stable snapshot")
      try! Data([1]).write(to: source.appendingPathComponent("C.crdownload"))
      try! Data([1]).write(to: new, options: .atomic)
      try! fm.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 50)], ofItemAtPath: new.path)
    case 1 where rows.count == 2:
      step = 2
      precondition(rows[0].file.name == "B.txt" && rows[0].pick.reasons.contains("observed"))
      precondition(app.current.count == 2)
      let index = app.current.firstIndex(where: { $0.file.name == "B.txt" })!
      app.select(index)
      original = app.selectedFile
      pass("FSEvents old-mtime arrival, no partial, live visible list")
      try! Data([2]).write(to: new, options: .atomic)
    case 2 where rows.first?.file != original:
      step = 3
      precondition(app.selectedFile == nil && !app.resolve(original!))
      precondition(app.current.contains(where: { $0.file == rows[0].file }))
      pass("replacement shown automatically, no selection substitution")
      let bytes = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
      pb.clearContents()
      pb.setData(bytes, forType: .png)
      app.importImage(pb)
    case 3 where p:
      step = 4
      let first = app.current[0]
      precondition(first.file.temporary && first.pick.reasons.contains("pinned"))
      precondition(
        pb.data(forType: .png)
          == (try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))))
      app.dismiss()
      precondition(first.file.valid())
      pass("explicit private PNG paste, unchanged pasteboard, retained after close")
      pb.releaseGlobally()
      let transport = NSPasteboard.withUniqueName()
      precondition(app.resolve(first.file, retain: true))
      precondition(transport.writeObjects([first.file.url as NSURL]))
      app.store.clean()
      let child = Process()
      child.executableURL = URL(fileURLWithPath: CommandLine.arguments[3])
      let fixtures = URL(fileURLWithPath: CommandLine.arguments[2]).deletingLastPathComponent()
        .deletingLastPathComponent()
      child.arguments = [
        fixtures.path, "--delayed-image", transport.name.rawValue, first.file.source.url.path,
      ]
      child.terminationHandler = { process in
        DispatchQueue.main.async {
          transport.releaseGlobally()
          precondition(process.terminationStatus == 0)
          app.quit()
        }
      }
      try! child.run()
    default: break
    }
  }
  app.configure()
  DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
    print("FAIL timeout at", step)
    exit(1)
  }
}
