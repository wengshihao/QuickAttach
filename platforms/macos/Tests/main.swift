import Foundation
import Shared

struct Failed: Error { let line: Int }
func require<T>(_ value: T?, line: Int = #line) throws -> T {
  guard let value else { throw Failed(line: line) }
  return value
}
func expect(_ value: Bool, line: Int = #line) throws {
  if !value { throw Failed(line: line) }
}
func expect<E: Error & Equatable, T>(throws wanted: E, line: Int = #line, _ body: () throws -> T)
  throws
{
  do { _ = try body() } catch let e as E where e == wanted { return }
  throw Failed(line: line)
}

let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
  "../../../fixtures"
).standardizedFileURL
let root = fixtures.appendingPathComponent("generated")
func sandbox(_ body: (URL) throws -> Void) throws {
  let d = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: d) }
  try body(d)
}
func sharedReplay() throws {
  let data = try Data(contentsOf: fixtures.appendingPathComponent("replay.json"))
  for example in try require(JSONSerialization.jsonObject(with: data) as? [JSON]) {
    let r = try JSONDecoder().decode(Decision.self, from: Engine().call(example))
    let expected = try require(example["expected"] as? JSON)
    try expect(r.items.map(\.id) == expected["ids"] as? [String])
    try expect(r.items.map(\.recentAt) == expected["recentAt"] as? [Int64])
    try expect(r.items.map(\.reasons) == expected["reasons"] as? [[String]])
  }
}
func filesAndIdentity() throws {
  try sandbox { u in
    let fm = FileManager.default
    let s = try require(Source(id: "a", url: u))
    let p = u.appendingPathComponent("报告 中文.pdf")
    try Data([1]).write(to: p)
    try Data().write(to: u.appendingPathComponent("C.crdownload"))
    try Data().write(to: u.appendingPathComponent(".hidden"))
    try fm.createSymbolicLink(
      at: u.appendingPathComponent("escape.pdf"),
      withDestinationURL: fixtures.appendingPathComponent("replay.json"))
    try fm.createDirectory(
      at: u.appendingPathComponent("bundle.app"), withIntermediateDirectories: true)
    let list = try require(scan(s))
    try expect(list.count == 1)
    let old = try require(list.first)
    try expect(old.valid())
    try Data([2]).write(to: p, options: .atomic)
    try expect(!old.valid())
    let replacement = try require(File(source: s, url: p))
    try expect(replacement.id != old.id)
    let q = u.appendingPathComponent("副本.pdf")
    try fm.moveItem(at: p, to: q)
    try expect(!replacement.valid())
    let moved = try require(File(source: s, url: q))
    try expect(moved.id == replacement.id)
    try fm.removeItem(at: q)
    try expect(!moved.valid())
    try fm.removeItem(at: u)
    try expect(scan(s) == nil)
  }
}
func snapshotsAndObservations() throws {
  let a = try require(Source(id: "d", url: root.appendingPathComponent("Downloads")))
  let b = try require(Source(id: "e", url: root.appendingPathComponent("Exports")))
  let left = try require(scan(a))
  let right = try require(scan(b))
  let catalog = Catalog()
  _ = try catalog.replace(left, session: "1")
  let observed = Dictionary(uniqueKeysWithValues: right.map { ($0.id, millis()) })
  let after = try catalog.replace(left + left + right, observed: observed, session: "1")
  try expect(after.count == 4)
  try expect(after.first?.file.source.id == "e")
  try expect(after.filter { $0.pick.conflictGroup != nil }.count == 2)
  // One new arrival must not make unrelated backfilled files look new.
  let arrived = try require(right.last)
  let single = try Catalog().replace(right, observed: [arrived.id: millis()], session: "single")
  try expect(single.first?.file == arrived)
  try expect(single.dropFirst().allSatisfy { $0.pick.reasons == ["modified"] })
  let again = try Catalog().replace(left + right, session: "2")
  try expect(again.first?.file.source.id == "d")
  try expect(again.allSatisfy { $0.pick.reasons == ["modified"] })
}
func pngLimitsAndExpiry() throws {
  try expect(throws: Failure.limit) { try ImageStore.check(width: 1, height: 40_000_001, size: 1) }
  try expect(throws: Failure.limit) {
    try ImageStore.check(width: Int.max, height: Int.max, size: 1)
  }
  try expect(throws: Failure.limit) { try ImageStore.check(width: 1, height: 1, size: 67_108_865) }
  try sandbox { u in
    let store = ImageStore(u)
    try expect(throws: Failure.decode) { try store.make(Data([0])) }
    let png = try Data(contentsOf: root.appendingPathComponent("Exports/蓝色 图片.png"))
    let f = try store.make(png, now: 0)
    let g = try store.make(png, now: 0)
    try expect(f.id != g.id)
    try expect(f.valid())
    try store.retainFile(f, now: 80000)
    try FileManager.default.removeItem(at: g.url)
    let safe = u.appendingPathComponent("outside.png")
    try png.write(to: safe)
    try FileManager.default.createSymbolicLink(at: g.url, withDestinationURL: safe)
    let reloaded = ImageStore(u)
    reloaded.clean(now: 86401)
    try expect(f.valid())
    reloaded.clean(busy: [f.id], now: 180000)
    try expect(f.valid())
    reloaded.clean(now: 180001)
    try expect(!f.valid())
    try expect(FileManager.default.fileExists(atPath: g.url.path))
    try expect(try Data(contentsOf: safe) == png)
  }
}
func sample(_ name: String) throws -> File {
  let u = root.appendingPathComponent(name)
  return try require(
    File(source: Source(id: "fixture", url: u.deletingLastPathComponent())!, url: u))
}
func pdf() throws {
  let a = try sample("Downloads/报价 单.pdf")
  let b = try sample("Exports/报价 单.pdf")
  let pair = try PDFPair(a, b)
  try expect(try pair.compare().area == 13)
  try expect(throws: PDFIssue.timeout) { try pair.compare { true } }
  try expect(try PDFPair(a, sample("Cases/副本.pdf")).compare().identical)
  for (name, issue) in [("插页", PDFIssue.count), ("版面", .layout), ("超页", .budget), ("损坏", .invalid)]
  {
    try expect(throws: issue) { try PDFPair(a, sample("Cases/" + name + ".pdf")).compare() }
  }
  try expect(try PDFPair(sample("Cases/扫描.pdf"), sample("Cases/扫描 (2).pdf")).compare().area == 4)
}

for (name, run) in [
  ("A10 replay", sharedReplay), ("A02 identity", filesAndIdentity),
  ("A03 snapshots", snapshotsAndObservations), ("A05 images", pngLimitsAndExpiry),
  ("v0.4 PDF", pdf),
] {
  do {
    try run()
    print("PASS", name)
  } catch {
    print("FAIL", name, error)
    exit(1)
  }
}
