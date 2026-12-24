import Bridge
import Foundation

/// Native frame adapter, owned by the serial index queue. The core asks for
/// metadata only when a row cannot be reused from the previous native frame.
public final class Catalog {
  public static let recentLimit = qa_recent_limit()
  public private(set) var service = qa_library_create()
  deinit { qa_library_destroy(service) }
  private var previous = [File]()
  private var groups = [String: UInt64]()
  private var pasteSessions = [String: UInt64]()
  private var pastes = [String: (File, UInt64)]()
  private var output = Array(repeating: QAPick(), count: recentLimit)

  public init() {}
  public func importImage(_ file: File, session: String) {
    if !session.isEmpty, pasteSessions[session] == nil {
      pasteSessions[session] = UInt64(pasteSessions.count + 1)
    }
    pastes[file.id] = (file, pasteSessions[session] ?? 0)
  }
  public func remove(_ file: File) { pastes.removeValue(forKey: file.id) }

  private final class Frame {
    let owner: Catalog, rows: [File], observed: [String: Int64]
    init(owner: Catalog, rows: [File], observed: [String: Int64]) {
      self.owner = owner
      self.rows = rows
      self.observed = observed
    }
    func describe(_ i: Int, old: Int) -> QAMetadata {
      let f = rows[i]
      let previous = owner.previous.indices.contains(old) ? owner.previous[old] : nil
      var value = QAMetadata()
      if f == previous {
        value.unchanged = 1
        return value
      }
      value.relocated = previous.map { $0.url == f.url ? 0 : 1 } ?? 0
      value.size = UInt64(clamping: f.stamp.size)
      value.modified = f.stamp.modified
      if let time = observed[f.id] {
        value.observed = 1
        value.observed_at = time
      }
      if let name = f.family {
        if owner.groups[name] == nil { owner.groups[name] = UInt64(owner.groups.count + 1) }
        value.family = owner.groups[name]!
      }
      value.temporary = f.temporary ? 1 : 0
      value.session = owner.pastes[f.id]?.1 ?? 0
      return value
    }
  }

  public func replace(
    _ incoming: [File], observed: [String: Int64] = [:], session: String, now: Int64 = millis()
  ) throws -> [Candidate] {
    if !pastes.isEmpty { pastes = pastes.filter { $0.value.0.valid() } }
    let rows = pastes.isEmpty ? incoming : incoming + pastes.values.map { $0.0 }
    // Share unchanged immutable rows across the boundary without exporting
    // native pointers. Rust handles overlapping edits, duplicates and removals.
    var start = 0
    var end = previous.count
    var stop = rows.count
    while start < min(end, stop), previous[start] === rows[start] { start += 1 }
    while end > start, stop > start, previous[end - 1] === rows[stop - 1] {
      end -= 1
      stop -= 1
    }
    let ids = rows[start..<stop].map { $0.stamp.opaqueID }
    let frame = Frame(owner: self, rows: rows, observed: observed)
    defer { withExtendedLifetime(frame) {} }
    let count = ids.withUnsafeBufferPointer { keys in
      output.withUnsafeMutableBufferPointer { result in
        qa_publish(
          service, start, end, keys.baseAddress, keys.count, pasteSessions[session] ?? 0,
          now, Unmanaged.passUnretained(frame).toOpaque(),
          { ctx, index, old, metadata in
            metadata!.pointee = Unmanaged<Frame>.fromOpaque(ctx!).takeUnretainedValue().describe(
              index, old: old)
          }, result.baseAddress, result.count)
      }
    }
    guard (0...output.count).contains(count),
      output.prefix(count).allSatisfy({ rows.indices.contains($0.slot) })
    else {
      qa_discard_frame(service)
      previous = []
      throw Failure.bridge
    }
    previous = rows
    return output.prefix(count).map { p in
      let file = rows[p.slot]
      let reasons =
        p.pinned != 0 ? ["observed", "pinned"] : p.observed != 0 ? ["observed"] : ["modified"]
      return Candidate(
        file: file,
        pick: Pick(
          id: file.id, revision: p.revision, recentAt: p.recent,
          reasons: reasons, conflictGroup: p.conflict == 0 ? nil : String(p.conflict),
          score: p.score))
    }
  }
}
