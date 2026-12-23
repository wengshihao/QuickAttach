import AppKit
import Shared

// Run the real recommendation views on two screens with synthetic source
// folders. The independent process never receives the user's preferences.
private func sample(_ phase: String) {
  var info = task_vm_info()
  var count = mach_msg_type_number_t(
    MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
  let capacity = Int(count)
  let result = withUnsafeMutablePointer(to: &info) { ptr in
    ptr.withMemoryRebound(to: integer_t.self, capacity: capacity) {
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
    }
  }
  precondition(result == KERN_SUCCESS)
  print("\(phase),\(info.phys_footprint)")
  fflush(stdout)
}

func runBench(_ app: App) {
  let screens = NSScreen.screens
  guard screens.count > 1 else {
    fputs("Connect a second display to run this check.\n", stderr)
    exit(2)
  }
  _ = app.hot.set(-1)
  let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
  app.grants = (1...5).map { i in
    let directory = root.appendingPathComponent("项目 \(i)", isDirectory: true)
    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    try! Data("QuickAttach".utf8).write(
      to: directory.appendingPathComponent(
        ["会议记录.txt", "设计方案.pdf", "设计方案.pdf", "截图.png", "产品调研与用户研究阶段性结论及下一阶段执行计划.md"][i - 1]))
    return Grant(directory)!
  }
  let update = app.index.update
  var started = false
  app.index.update = { rows, errors, epoch, session, explicit in
    update?(rows, errors, epoch, session, explicit)
    guard !started, rows.count == 5 else { return }
    started = true
    print("phase,footprint_bytes")
    sample("index")
    func step(_ n: Int) {
      let names = ["primary", "secondary", "return", "settings"]
      guard n < names.count else {
        sample("hidden")
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
          sample("idle60")
          app.quit()
        }
        return
      }
      if n == 3 {
        app.drawSettings()
        app.settings.ignoresMouseEvents = true
        app.settings.orderFrontRegardless()
      } else {
        app.attachment.showFixture(on: screens[n % 2])
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
        sample(names[n])
        if n == 3 { app.settings.close() } else { app.attachment.hide() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { step(n + 1) }
      }
    }
    DispatchQueue.main.async { step(0) }
  }
  app.configure()
  DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if !started { exit(1) } }
}
