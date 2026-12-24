import AppKit
import Shared

func physical() -> UInt64 {
  var t = task_vm_info()
  var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: t) / MemoryLayout<integer_t>.size)
  let size = Int(count)
  let r = withUnsafeMutablePointer(to: &t) { p in
    p.withMemoryRebound(to: integer_t.self, capacity: size) {
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
    }
  }
  return r == KERN_SUCCESS ? t.phys_footprint : 0
}
func report(_ key: String, _ value: Any) {
  print("\(key),\(value)")
  fflush(stdout)
}
func timer() -> Double { ProcessInfo.processInfo.systemUptime }
func runBench(_ app: App) {
  let start = timer()
  let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
  app.grants = (0..<3).compactMap { Grant(root.appendingPathComponent("Bench/\($0)")) }
  precondition(app.grants.count == 3)
  var started = false
  let prior = app.index.update
  app.index.update = { rows, err, epoch, origin, explicit in
    prior?(rows, err, epoch, origin, explicit)
    guard !started, rows.count >= Placement.visibleCount else { return }
    started = true
    report("index_ms", (timer() - start) * 1000)
    report("before_ui_bytes", physical())
    for i in 0...100 {
      autoreleasepool {
        let before = timer()
        app.hot.perform()
        app.panel.displayIfNeeded()
        CATransaction.flush()
        precondition(app.current.count == rows.count)
        if i > 0 { report("handler_ms", (timer() - before) * 1000) }
        app.previous = nil
        app.dismiss()
      }
    }
    _ = app.hot.set(-1)
    app.panel.orderOut(nil)
    let before = clock()
    let t = timer()
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { report("idle_bytes", physical()) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
      report("cpu_pct", Double(clock() - before) / Double(CLOCKS_PER_SEC) / (timer() - t) * 100)
      let engine = Engine()
      let events = (0..<600).map { i -> JSON in
        [
          "eventId": "e\(i)", "kind": "snapshot", "id": "f\(i)", "sourceId": "d\(i%3)",
          "revision": 1, "mtime": i, "at": 900,
        ]
      }
      let q: JSON = ["now": 1000, "policy": "recent-v1", "limit": 5]
      _ = try! engine.rank(events, query: q)
      for _ in 0..<100 {
        let b = timer()
        let d = try! engine.rank(query: q)
        report("rank_ms", (timer() - b) * 1000)
        precondition(d.items.count == 5)
      }
      app.grants = ["Downloads", "Exports"].compactMap { Grant(root.appendingPathComponent($0)) }
      app.configure()
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        app.show()
        app.select(0)
        app.peek()
        precondition(app.preview?.isVisible == true)
        var peak = physical()
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
          peak = max(peak, physical())
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
          report("preview_peak_bytes", peak)
          app.closePreview()
          app.quit()
        }
      }
    }
  }
  app.configure()
  DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
    if !started {
      report("index_timeout", 1)
      exit(1)
    }
  }
}
