import AppKit
import Shared

// Test-only process, isolated preferences, temporary source data and offscreen
// AppKit views. No Accessibility access or actions on browser windows.
private let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
private let lang = CommandLine.arguments[2]
private let zh = lang == "zh-Hans"

func capture(_ view: NSView, _ name: String) {
  view.layoutSubtreeIfNeeded()
  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
  view.cacheDisplay(in: view.bounds, to: rep)
  let file = output.appendingPathComponent("\(name)-\(lang).png")
  try! rep.representation(using: .png, properties: [:])!.write(to: file)
  func inspect(_ v: NSView) {
    if let text = v as? NSTextField, !text.stringValue.isEmpty {
      let w = text.intrinsicContentSize.width
      if w > text.bounds.width + 2 {
        print("Check text width", name, Int(w), Int(text.bounds.width), text.stringValue.prefix(35))
      }
    }
    for child in v.subviews { inspect(child) }
  }
  inspect(view)
}

func runBench(_ app: App) {
  _ = app.hot.set(-1)
  app.conflict = false
  app.grants = []
  NSApp.appearance = NSAppearance(named: .aqua)
  precondition(L("Settings…") == (zh ? "设置…" : "Settings…"))
  precondition(L("%ld min ago", 6) == (zh ? "6 分钟前" : "6 min ago"))
  precondition(PickerHost.safari.accepts(title: "上传", prompt: true))
  precondition(PickerHost.safari.accepts(title: "Upload", prompt: true))
  precondition(!PickerHost.safari.accepts(title: "Upload", prompt: false))
  precondition(PickerHost.chrome.accepts(title: "Open", prompt: false))
  precondition(PickerHost.chrome.accepts(title: "打开", prompt: false))
  app.render()
  capture(app.glass, "welcome")
  app.drawSettings()
  capture(app.settings.contentView!, "settings")
  let names =
    zh
    ? ["提案.pdf", "提案.pdf", "首页设计.png", "项目预算.xlsx", "会议纪要.docx"]
    : ["Proposal.pdf", "Proposal.pdf", "Homepage.png", "Budget.xlsx", "Meeting notes.docx"]
  let sources = zh ? ["导出", "下载", "桌面"] : ["Exports", "Downloads", "Desktop"]
  let dirs = sources.map { output.appendingPathComponent($0, isDirectory: true) }
  for dir in dirs {
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  let fm = FileManager.default
  for (i, name) in names.enumerated() {
    let path = dirs[[0, 1, 2, 1, 2][i]].appendingPathComponent(name).path
    precondition(
      fm.createFile(
        atPath: path,
        contents: Data(repeating: 65, count: [1_530_200, 1_431_250, 816300, 75000, 98400][i])))
    try! fm.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-Double([12, 180, 720, 1260, 7200][i]))],
      ofItemAtPath: path)
  }
  app.grants = dirs.map { Grant($0)! }
  let original = app.index.update
  app.index.update = { rows, errors, epoch, session, flag in
    original?(rows, errors, epoch, session, flag)
    guard rows.count == 5 else { return }
    app.refresh()
    capture(app.glass, "recent")
    app.attachment.showFixture(on: NSScreen.screens[0])
    app.attachment.hide()
    print("PASS", lang, "AppKit screens, system prompt recognition and format strings")
    app.quit()
  }
  app.configure()
  DispatchQueue.main.asyncAfter(deadline: .now() + 9) { exit(3) }
}
