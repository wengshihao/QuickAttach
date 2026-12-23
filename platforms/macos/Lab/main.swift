import Foundation
import Shared

let engine = Engine()
let events = (0...2).map { i -> JSON in
  [
    "id": "ID\(i)", "eventId": "e\(i)", "mtime": 100 + i, "at": 1100,
    "kind": i == 0 ? "added" : "snapshot", "revision": 1,
  ]
}
let result = try engine.rank(events, query: ["now": 1250])
precondition(result.items.map { $0.id } == ["ID0", "ID2", "ID1"])
guard CommandLine.arguments.count > 1 else {
  print(result.items.map { ($0.id, $0.reasons) })
  exit(0)
}
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func sample(_ path: String) throws -> File {
  let u = root.appendingPathComponent(path)
  guard let s = Source(id: "sample", url: u.deletingLastPathComponent()),
    let f = File(source: s, url: u)
  else { throw Failure.invalid }
  return f
}
let base = "Downloads/报价 单.pdf"
let tests = [
  ("price", base, "Exports/报价 单.pdf"), ("scan", "Cases/扫描.pdf", "Cases/扫描 (2).pdf"),
  ("footer", base, "Cases/页脚.pdf"), ("mixed", base, "Cases/标志.pdf"), ("copy", base, "Cases/副本.pdf"),
  ("insert", base, "Cases/插页.pdf"), ("layout", base, "Cases/版面.pdf"),
  ("limit", base, "Cases/超页.pdf"), ("corrupt", base, "Cases/损坏.pdf"),
]
var rows = [JSON]()
for (tag, a, b) in tests {
  let start = ProcessInfo.processInfo.systemUptime
  var r: JSON = ["case": tag]
  do {
    let d = try PDFPair(sample(a), sample(b)).compare()
    r["area"] = d.area
    r["interior"] = d.interior
    r["pages"] = d.pages
    r["identical"] = d.identical
  } catch { r["fallback"] = String(describing: error) }
  r["ms"] = (ProcessInfo.processInfo.systemUptime - start) * 1000
  rows.append(r)
}
let out = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
print(String(decoding: out, as: UTF8.self))
