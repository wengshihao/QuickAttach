import AppKit
import CryptoKit
import UniformTypeIdentifiers

let corpus = URL(
  fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "fixtures/generated",
  isDirectory: true)
let known =
  (try? JSONDecoder().decode(
    [String: String].self, from: Data(contentsOf: corpus.appendingPathComponent("known.json"))))
  ?? [:]
// Compare decoded pixels, since ImageIO may change metadata and compression.
func pixels(_ url: URL) -> Data? {
  guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
    CGImageSourceGetType(source) as String? == UTType.png.identifier,
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
    image.width == 480, image.height == 300,
    let space = CGColorSpace(name: CGColorSpace.sRGB),
    let context = CGContext(
      data: nil, width: 480, height: 300, bitsPerComponent: 8, bytesPerRow: 1920,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { return nil }
  context.draw(image, in: CGRect(x: 0, y: 0, width: 480, height: 300))
  guard let p = context.data else { return nil }
  return Data(bytes: p, count: 1920 * 300)
}
let status = NSTextField(wrappingLabelWithString: "等待操作")
@discardableResult func check(_ urls: [URL], _ route: String) -> Bool {
  let ids = urls.map { url -> String in
    if url.hasDirectoryPath { return "目录" }
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size < 64 * 1024 * 1024,
      let data = try? Data(contentsOf: url)
    else { return "拒绝" }
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return "\(known[digest] ?? "未知") · \(data.count) B · \(digest.prefix(12))"
  }
  status.stringValue = route + "　" + ids.joined(separator: "\n")
  print(status.stringValue)
  fflush(stdout)
  return ids.count == 1 && !["拒绝", "目录"].contains(ids[0]) && !ids[0].hasPrefix("未知")
}
final class Drop: NSView {
  var onlyPDF = false
  var delivered = false
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
  private func signal(_ note: String) {
    status.stringValue = note
    print(note)
    fflush(stdout)
  }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    delivered = false
    signal("已进入接收区 · mask \(sender.draggingSourceOperationMask.rawValue)")
    return draggingUpdated(sender)
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    sender.draggingSourceOperationMask.intersection(.copy)
  }
  override func draggingExited(_ sender: NSDraggingInfo?) {
    if !delivered { signal("已离开接收区，未交付") }
  }
  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let ready =
      sender.draggingSourceOperationMask.contains(.copy)
      && sender.draggingPasteboard.availableType(from: [.fileURL]) != nil
    signal(ready ? "已准备复制" : "拒绝 · 仅接收文件复制")
    return ready
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    delivered = accept(sender.draggingPasteboard, route: "拖放")
    return delivered
  }
  func accept(_ board: NSPasteboard, route: String) -> Bool {
    guard let items = board.pasteboardItems, items.count == 1,
      let value = items.first?.string(forType: .fileURL), let url = URL(string: value),
      url.isFileURL, [nil, "", "localhost"].contains(url.host), !url.hasDirectoryPath
    else {
      signal("拒绝 · 仅接收单个本地文件")
      return false
    }
    if onlyPDF && url.pathExtension.lowercased() != "pdf" {
      signal("拒绝 · 此区域仅接收 PDF")
      return false
    }
    return check([url], route)
  }
}
final class Host: NSObject, NSApplicationDelegate {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 610, height: 380),
    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
  let modes = ["打开", "Sheet", "仅 PDF", "多选", "目录", "保存", "普通提示"]
  func applicationDidFinishLaunching(_ note: Notification) {
    if CommandLine.arguments.count == 5, CommandLine.arguments[2] == "--delayed-image" {
      let board = NSPasteboard(name: NSPasteboard.Name(CommandLine.arguments[3]))
      let folder = URL(fileURLWithPath: CommandLine.arguments[4], isDirectory: true)
        .resolvingSymlinksInPath()
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
        guard let items = board.pasteboardItems, items.count == 1,
          let string = items[0].string(forType: .fileURL), let url = URL(string: string),
          url.isFileURL,
          url.lastPathComponent.hasPrefix("QuickAttach-"),
          url.resolvingSymlinksInPath().deletingLastPathComponent().path == folder.path,
          let expected = pixels(corpus.appendingPathComponent("Exports/蓝色 图片.png")),
          pixels(url) == expected
        else { exit(1) }
        print("PASS cross-process delayed read, all 480x300 pixels identical")
        fflush(stdout)
        NSApp.terminate(nil)
      }
      return
    }
    if CommandLine.arguments.contains("--check-url") {
      let receiver = Drop()
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      let a = corpus.appendingPathComponent("Downloads/报价 单.pdf") as NSURL
      let b = corpus.appendingPathComponent("Exports/报价 单.pdf") as NSURL
      for (file, tag) in [(a, "D01"), (b, "E13")] {
        board.clearContents()
        guard board.writeObjects([file]), receiver.accept(board, route: "URL 核验"),
          status.stringValue.contains(tag)
        else { exit(1) }
      }
      board.clearContents()
      guard board.writeObjects([a, b]), !receiver.accept(board, route: "拒绝多选") else { exit(1) }
      print("PASS multi-file rejection")
      receiver.onlyPDF = true
      board.clearContents()
      let image = corpus.appendingPathComponent("Exports/蓝色 图片.png") as NSURL
      guard board.writeObjects([image]), !receiver.accept(board, route: "拒绝图片") else { exit(1) }
      print("PASS PNG rejection in PDF-only mode")
      NSApp.terminate(nil)
      return
    }
    window.title = "QuickAttach · 原生接收测试"
    window.isReleasedWhenClosed = false
    let view = window.contentView!
    for (i, m) in modes.enumerated() {
      let b = NSButton(title: m, target: self, action: #selector(show(_:)))
      b.tag = i
      b.frame = NSRect(x: 12 + 84 * i, y: 320, width: 84, height: 34)
      view.addSubview(b)
    }
    let box = Drop(frame: NSRect(x: 24, y: 124, width: 562, height: 168))
    box.onlyPDF = CommandLine.arguments.contains("--pdf-only")
    box.wantsLayer = true
    box.layer?.cornerRadius = 16
    box.layer?.backgroundColor = NSColor.systemTeal.withAlphaComponent(0.13).cgColor
    box.registerForDraggedTypes([.fileURL])
    view.addSubview(box)
    let text = NSTextField(labelWithString: box.onlyPDF ? "拖入测试 PDF　·　拒绝其他类型" : "将一个测试文件拖到这里　·　仅复制")
    text.frame = NSRect(x: 20, y: 70, width: 522, height: 28)
    text.alignment = .center
    box.addSubview(text)
    status.frame = NSRect(x: 28, y: 10, width: 550, height: 90)
    view.addSubview(status)
    window.center()
    if CommandLine.arguments.contains("--secondary"),
      let screen = NSScreen.screens.first(where: { $0.frame.minX < 0 })
    {
      window.setFrameTopLeftPoint(
        NSPoint(x: screen.visibleFrame.maxX - 1120, y: screen.visibleFrame.maxY - 32))
    }
    if CommandLine.arguments.contains("--drag-check"), let screen = NSScreen.screens.first {
      window.level = .floating
      window.setFrameTopLeftPoint(
        NSPoint(x: screen.visibleFrame.midX - 65, y: screen.visibleFrame.maxY - 56))
    }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    if CommandLine.arguments.contains("--probe") { probe([0, 1, 2, 3, 4, 5, 6, 0]) }
  }
  func probe(_ modes: [Int]) {
    guard let index = modes.first else {
      NSApp.terminate(nil)
      return
    }
    let button = NSButton()
    button.tag = index
    print("panel", self.modes[index])
    fflush(stdout)
    show(button)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
      let child = Process()
      child.executableURL = Bundle.main.executableURL!.deletingLastPathComponent()
        .appendingPathComponent("Observer")
      try? child.run()
      child.waitUntilExit()
      if index == 6 {
        if let sheet = self.window.attachedSheet { self.window.endSheet(sheet) }
      } else {
        self.activePanel?.cancel(nil)
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
        self.probe(Array(modes.dropFirst()))
      }
    }
  }
  var activePanel: NSSavePanel?
  @objc func show(_ b: NSButton) {
    if b.tag == 6 {
      let a = NSAlert()
      a.messageText = "普通提示"
      a.beginSheetModal(for: window)
      return
    }
    let panel: NSSavePanel = b.tag == 5 ? NSSavePanel() : NSOpenPanel()
    activePanel = panel
    panel.directoryURL = corpus.appendingPathComponent("Downloads")
    if let p = panel as? NSOpenPanel {
      p.canChooseFiles = b.tag != 4
      p.canChooseDirectories = b.tag == 4
      p.allowsMultipleSelection = b.tag == 3
      if b.tag == 2 { p.allowedContentTypes = [.pdf] }
    }
    let done: (NSApplication.ModalResponse) -> Void = { r in
      if r != .OK {
        status.stringValue = "已取消"
        return
      }
      if let p = panel as? NSOpenPanel {
        check(p.urls, "确认")
      } else {
        status.stringValue = "已确认保存位置，未写入"
      }
    }
    if b.tag == 1 {
      panel.beginSheetModal(for: window, completionHandler: done)
    } else {
      panel.begin(completionHandler: done)
    }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
let app = NSApplication.shared
let host = Host()
app.delegate = host
app.setActivationPolicy(.regular)
app.run()
