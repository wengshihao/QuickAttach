import AppKit
import Shared

// Exercise identity and routing against real files without reading the user's sources.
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
  // Both file and folder panels can expose a focused list and disabled OK.
  // Their second read must come after the complete safety interval.
  let deadline = PickerTiming.deadline(.safari, observedAt: 10)
  precondition(deadline == 10.32 && PickerTiming.deadline(.chrome, observedAt: 10) == 10)
  precondition(PickerTiming.retries.reduce(0, +) < PickerTiming.fallback)
  precondition(PickerHost.chrome.accepts(title: "打开", prompt: false))
  precondition(!PickerHost.chrome.accepts(title: "上传", prompt: true))
  precondition(!PickerHost.chrome.accepts(title: "保存", prompt: false))
  precondition(PickerHost.safari.accepts(title: "上传", prompt: true))
  precondition(!PickerHost.safari.accepts(title: "上传", prompt: false))
  precondition(!PickerHost.safari.accepts(title: "打开", prompt: true))
  precondition(!PickerHost.canAttach(confirmEnabled: true, alreadyAttached: false))
  precondition(!PickerHost.canAttach(confirmEnabled: nil, alreadyAttached: false))
  precondition(PickerHost.canAttach(confirmEnabled: false, alreadyAttached: false))
  precondition(!PickerHost.canAttach(confirmEnabled: true, alreadyAttached: true))
  precondition(!PickerHost.canAttach(confirmEnabled: nil, alreadyAttached: true))
  precondition(
    PickerHost.canAttach(confirmEnabled: true, alreadyAttached: true, hasSingleSelection: true))
  precondition(
    !PickerHost.canAttach(confirmEnabled: true, alreadyAttached: false, hasSingleSelection: true))
  precondition(FolderRoute.forDirectory(SourcePreset.downloads.folder!) == .downloads)
  precondition(FolderRoute.forDirectory(SourcePreset.desktop.folder!) == .desktop)
  precondition(FolderRoute.forDirectory(a.source.url) == .custom)
  precondition(FolderRoute.forDirectory(b.source.url) == .custom)
  let menu: [(String, URL?)] = [("桌面", nil), ("下载", nil), ("桌面 导出", nil)]
  precondition(PickerRules.destination(SourcePreset.downloads.folder!, options: menu) == 1)
  precondition(PickerRules.destination(SourcePreset.desktop.folder!, options: menu) == 0)
  precondition(PickerRules.destination(a.source.url, options: menu) == nil)
  precondition(PickerRules.destination(b.source.url, options: menu) == 2)
  precondition(PickerRules.destination(b.source.url, options: menu + menu) == nil)
  precondition(PickerRules.destination(b.source.url, options: [("桌面 导出", a.source.url)]) == nil)
  precondition(
    PickerRules.destination(b.source.url, options: menu + [("Other", b.source.url)]) == 3)
  let folder = PickerRules.directory(b)!
  precondition(folder == b.source.url.path + "/" && !folder.contains(b.name))
  precondition(PickerRules.exactDirectory(b.source.url.path, folder))
  precondition(PickerRules.exactDirectory(folder, folder))
  for bad in [folder + b.name, folder + "../", folder + "x", "file://" + folder] {
    precondition(!PickerRules.exactDirectory(bad, folder))
  }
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
  func pass(_ text: String) {
    print("PASS", text)
    fflush(stdout)
  }
  let screens = [
    CGRect(x: 0, y: 30, width: 1870, height: 1020),
    CGRect(x: -1728, y: 0, width: 1728, height: 1090),
  ]
  let size = CGSize(width: 300, height: 247)
  func place(_ frame: CGRect) -> CGRect? {
    Placement.side(of: frame, primaryHeight: 1080, visible: screens, size: size)
  }
  let sheet = CGRect(x: 495, y: 331, width: 880, height: 448)
  precondition(place(sheet) == CGRect(x: 1385, y: 502, width: 300, height: 247))
  precondition(place(sheet.offsetBy(dx: -1650, dy: -50))!.maxX < 0)
  precondition(place(sheet.offsetBy(dx: 490, dy: 0))!.maxX < sheet.minX + 490)
  precondition(place(CGRect(x: -80, y: 100, width: 880, height: 448)) == nil)
  precondition(place(CGRect(x: 5, y: 50, width: 1860, height: 980)) == nil)
  precondition(place(CGRect(x: 50, y: 50, width: 100, height: 80)) == nil)
  precondition(place(CGRect(x: 50, y: 40, width: 1800, height: 400))!.maxY < 640)
  pass("AX placement, both sides, below, secondary display, clipped and undersized rejection")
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
      precondition(app.message.contains("未读取到"))
      pass("empty image request, first stable snapshot")
      try! Data([1]).write(to: source.appendingPathComponent("C.crdownload"))
      try! Data([1]).write(to: new, options: .atomic)
      try! fm.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 50)], ofItemAtPath: new.path)
    case 1 where rows.count == 2:
      step = 2
      precondition(rows[0].file.name == "B.txt" && rows[0].pick.reasons.contains("observed"))
      precondition(app.current.count == 1 && app.current.first?.file.name == "A.txt")
      pass("FSEvents old-mtime arrival, no partial, pinned visible row")
      app.refresh()
      try! Data([2]).write(to: new, options: .atomic)
    case 2 where rows.first?.file != app.selectedFile:
      step = 3
      precondition(app.selectedFile?.name == "B.txt" && !app.resolve(app.selectedFile!))
      pass("stale delivery blocked, no selection substitution")
      app.refresh()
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
