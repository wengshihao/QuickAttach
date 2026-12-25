// v0.12.0 benchmark only. Its internal view API has no Objective-C or Rust entry point.
import AppKit
import Shared

// Synthetic files only. Exercise the same UI, watcher and ranking code as the app,
// with no Accessibility permission, network requests or visible windows.
private func time() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
private func cpu() -> Double { Double(clock()) * 1000 / Double(CLOCKS_PER_SEC) }
private func report(_ name: String, _ samples: [Double]) {
  let s = samples.sorted()
  let median = (s[(s.count - 1) / 2] + s[s.count / 2]) / 2
  print(name, s.count, String(format: "%.6f %.6f", median, s[(s.count * 95 - 1) / 100]))
  fflush(stdout)
}
private func bench(_ name: String, _ n: Int, _ run: (Int) -> Void) {
  var timings = [Double]()
  for i in 0...n {
    let start = time()
    autoreleasepool { run(i) }
    if i > 0 { timings.append(time() - start) }
  }
  report(name, timings)
}

func runBench(_ app: App) {
  _ = app.hot.set(-1)
  let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
  precondition(root.lastPathComponent.hasPrefix("quickattach-perf-"))
  let grants = (0..<3).map { Grant(root.appendingPathComponent("S\($0)"))! }
  let sources = grants.map { $0.resolve()! }
  let n = Int(CommandLine.arguments[2])!
  let index = app.index
  let epoch = 42
  var start = time()
  var work = cpu()
  var saves = [Double]()
  var saveCPU = [Double]()
  var audits = [Double]()
  var auditCPU = [Double]()
  var target: URL?
  var initial = true
  var waiting = false
  var lastSize = 0
  func localTests(_ rows: [Candidate]) {
    let roots = Set(sources.map(\.key))
    bench("walk", n > 3000 ? 5 : 12) { pass in
      var total = 0
      for source in sources {
        let tree = FolderTree(root: source, otherRoots: roots)
        let ok = tree.visit(source, recursive: true, cancelled: { false }) { folder, url, stamp in
          total += 1
          if pass == 0 && total == 1 { precondition(File(source: folder, url: url)?.stamp == stamp) }
        }
        precondition(ok)
      }
      precondition(total == n)
    }
    // Measure rebuilding from a genuinely empty panel separately from
    // redelivery and reordering of a populated recommendation list.
    bench("panel-cold", 20) { _ in
      app.latest = []
      app.refresh()
      app.latest = rows
      app.refresh()
      precondition((app.recentScroll?.items[0] as? Row)?.item.file === rows[0].file)
    }
    app.latest = rows
    bench("panel-rebuild", 100) { _ in
      app.refresh()
      precondition(app.current.count == 100)
    }
    // File order changes without changing the size of the panel. Check
    // the actual bound controls, including after returning to the first order.
    var swapped = rows
    swapped.swapAt(0, 1)
    bench("panel-reorder", 100) { i in
      app.latest = i.isMultiple(of: 2) ? swapped : rows
      app.refresh()
      for index in 0...1 {
        let row = app.recentScroll?.items[index] as? Row
        precondition(row?.item.file === app.latest[index].file)
      }
    }
    app.latest = rows
    app.refresh()
    bench("select-visible", 100) { i in
      let target = i % 5
      app.select(target)
      precondition(app.selectedFile === rows[target].file)
      precondition((app.recentScroll?.items[target] as? Row)?.selected == true)
    }
    bench("scroll-100", 10) { _ in
      app.refresh()
      for i in stride(from: 5, to: 100, by: 5) { app.recentScroll!.move(to: CGFloat(i)) }
      precondition(app.recentScroll!.items[99] != nil)
    }
    print("PASS", n, "files, 3 sources, 100 suggestions")
    exit(0)
  }
  index.update = { rows, errors, e, _, _ in
    guard e == epoch else { return }
    precondition(errors.isEmpty && rows.count == 100)
    if initial {
      let elapsed = time() - start
      let used = cpu() - work
      report("initial-wall", [elapsed])
      report("initial-cpu", [used])
      initial = false
      let expected = (n - 100..<n).reversed().map {
        String(format: "Item-%05d.", $0) + ($0.isMultiple(of: 4) ? "pdf" : "xlsx")
      }
      precondition(rows.map { $0.file.name } == expected)
      target = rows.last!.file.url
      precondition(target!.path.hasPrefix(root.path + "/"))
    } else if waiting {
      guard let file = rows.first?.file, file.url == target, file.stamp.size == lastSize else {
        return
      }
      saves.append(time() - start)
      saveCPU.append(cpu() - work)
    } else {
      audits.append(time() - start)
      auditCPU.append(cpu() - work)
    }
    if saves.count == 12 {
      report("audit-wall", audits)
      report("audit-cpu", auditCPU)
      report("save-wall", saves)
      report("save-cpu", saveCPU)
      index.configure([], epoch: epoch + 1, clear: true)
      index.queue.sync {}
      localTests(rows)
      return
    }
    waiting = audits.count >= 3
    work = cpu()
    start = time()
    if waiting {
      lastSize = 50 + saves.count
      try! Data(repeating: 1, count: lastSize).write(to: target!)
    } else {
      index.reconcile(full: true)
    }
  }
  index.configure(grants, epoch: epoch)
  DispatchQueue.main.asyncAfter(deadline: .now() + 100) { exit(3) }
}
