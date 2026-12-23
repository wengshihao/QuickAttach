import AppKit
import Shared

// Synthetic decisions only. This executable is not a host adapter.
struct Trial: Decodable {
  let `case`: String, expected: String, adaptive: Decision, fixed: Decision
}
let path = URL(fileURLWithPath: CommandLine.arguments[1])
let cases = try JSONDecoder().decode([Trial].self, from: Data(contentsOf: path))
let captions = ["高分", "低分", "同分", "相似", "权限失效", "手动低分", "空列表"]
final class Demo: NSObject, NSApplicationDelegate {
  let w = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 560, height: 450), styleMask: [.titled, .closable],
    backing: .buffered, defer: false)
  let task = NSPopUpButton(),
    policy = NSSegmentedControl(
      labels: ["固定列表", "自适应"], trackingMode: .selectOne, target: nil, action: nil)
  let body = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 354))
  var expanded = false
  func applicationDidFinishLaunching(_ n: Notification) {
    w.title = "QuickAttach　·　合成回放"
    w.isReleasedWhenClosed = false
    task.addItems(withTitles: captions)
    task.frame = NSRect(x: 22, y: 385, width: 215, height: 34)
    task.target = self
    task.action = #selector(change)
    policy.frame = NSRect(x: 284, y: 382, width: 246, height: 38)
    policy.target = self
    policy.action = #selector(change)
    policy.selectedSegment = 1
    w.contentView!.addSubview(task)
    w.contentView!.addSubview(policy)
    w.contentView!.addSubview(body)
    render()
    w.center()
    w.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc func change() {
    expanded = false
    render()
  }
  @objc func expand() {
    expanded.toggle()
    render()
  }
  func label(_ text: String, _ y: CGFloat, _ bold: Bool = false) {
    let field = NSTextField(labelWithString: text)
    field.frame = NSRect(x: 32, y: y, width: 500, height: 28)
    field.font = .systemFont(ofSize: bold ? 17 : 13, weight: bold ? .semibold : .regular)
    field.textColor = bold ? .labelColor : .secondaryLabelColor
    body.addSubview(field)
  }
  func render() {
    body.subviews.forEach { $0.removeFromSuperview() }
    let trial = cases[task.indexOfSelectedItem]
    let d = policy.selectedSegment == 1 ? trial.adaptive : trial.fixed
    let title = [
      "single": "单项快捷入口", "pair": "两个相似候选，未预选", "list": "紧凑列表", "fixed": "固定列表", "quiet": "保持安静",
      "manual": "不附着，仅可手动进入",
    ]
    label(title[d.mode] ?? d.mode, 300, true)
    let count = ["single": 1, "pair": 2, "list": 3, "quiet": 0, "manual": 0][d.mode] ?? 5
    let n = expanded ? 5 : count
    for (i, item) in d.items.prefix(n).enumerated() {
      let y: CGFloat = 234 - CGFloat(i) * 55
      label("文件 " + item.id + "　　" + item.reasons.joined(separator: " · "), y)
    }
    if d.items.count > count {
      let b = NSButton(
        title: expanded ? "收起" : count == 0 ? "手动打开" : "展开全部", target: self,
        action: #selector(expand))
      b.frame = NSRect(x: 405, y: 290, width: 118, height: 36)
      body.addSubview(b)
    }
    label("原始顺序　" + d.items.map { $0.id }.joined(separator: "  →  ") + "　　合成场景，不连接真实宿主", 8)
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
guard
  cases.count == captions.count
    && cases.allSatisfy({
      $0.adaptive.mode == $0.expected && $0.fixed.items.map(\.id) == $0.adaptive.items.map(\.id)
    })
else { exit(1) }
if CommandLine.arguments.contains("--check") {
  print("PASS AppKit replay data", cases.count)
} else {
  let app = NSApplication.shared
  let demo = Demo()
  app.delegate = demo
  app.setActivationPolicy(.regular)
  app.run()
}
