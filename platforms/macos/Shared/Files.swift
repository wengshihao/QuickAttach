import Darwin
import Foundation
import UniformTypeIdentifiers

public struct Stamp: Equatable {
  public let key: String, size: Int64, modified: Int64
  let mtimeNS: Int, change: Int, changeNS: Int
  init(_ st: stat) {
    key = "\(st.st_dev).\(st.st_ino).\(st.st_birthtimespec.tv_sec).\(st.st_birthtimespec.tv_nsec)"
    size = st.st_size
    modified = Int64(st.st_mtimespec.tv_sec) * 1000 + Int64(st.st_mtimespec.tv_nsec / 1_000_000)
    mtimeNS = st.st_mtimespec.tv_nsec
    change = st.st_ctimespec.tv_sec
    changeNS = st.st_ctimespec.tv_nsec
  }
  public func sameContentStamp(as other: Stamp) -> Bool {
    key == other.key && size == other.size && modified == other.modified && mtimeNS == other.mtimeNS
  }
  public static func read(_ url: URL, directory: Bool = false) -> Stamp? {
    var s = stat()
    guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
      (s.st_flags & UInt32(UF_HIDDEN | 0x4000_0000)) == 0, access(url.path, R_OK) == 0
    else { return nil }
    return Stamp(s)
  }
}
public struct Source: Equatable {
  // id belongs to the grant. url and key always identify the file's actual
  // parent, so picker navigation and same-name checks stay exact.
  private struct Ancestor: Equatable {
    let url: URL, key: String
  }
  private let ancestors: [Ancestor]
  public let id: String, url: URL, key: String
  public var rootKey: String { ancestors.first?.key ?? key }
  public var isNested: Bool { !ancestors.isEmpty }
  public func passesThroughSubfolder(_ folderKey: String) -> Bool {
    isNested && (key == folderKey || ancestors.dropFirst().contains { $0.key == folderKey })
  }
  public init?(id: String, url: URL) {
    let u = url.standardizedFileURL
    guard let stamp = Stamp.read(u, directory: true), u.path != "/" else { return nil }
    self.id = id
    self.url = u
    key = stamp.key
    ancestors = []
  }
  private init(parent: Source, url: URL, key: String) {
    id = parent.id
    self.url = url
    self.key = key
    ancestors = parent.ancestors + [Ancestor(url: parent.url, key: parent.key)]
  }

  public func child(_ directory: URL) -> Source? {
    guard directory.isFileURL,
      directory.deletingLastPathComponent().standardizedFileURL.path == url.path,
      ![".", ".."].contains(directory.lastPathComponent),
      File.acceptsName(directory),
      let stamp = Stamp.read(directory, directory: true),
      stamp.key != key, !ancestors.contains(where: { $0.key == stamp.key }),
      let values = try? directory.resourceValues(forKeys: [
        .isPackageKey, .isHiddenKey, .isAliasFileKey, .isSymbolicLinkKey, .isVolumeKey,
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
      ]),
      values.isPackage == false, values.isHidden != true,
      values.isSymbolicLink != true, values.isAliasFile != true, values.isVolume != true,
      values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current
    else { return nil }
    // A bookmark may use /var while the directory listing uses /private/var.
    // Build on the verified parent so each level keeps the same spelling.
    let child = url.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
    return Source(parent: self, url: child, key: stamp.key)
  }
  public var valid: Bool {
    for ancestor in ancestors {
      guard Stamp.read(ancestor.url, directory: true)?.key == ancestor.key else { return false }
    }
    return Stamp.read(url, directory: true)?.key == key
  }
}
public struct File: Equatable {
  public let source: Source, url: URL, stamp: Stamp, kind: String?
  public var id: String { stamp.key }
  public var name: String { url.lastPathComponent }
  public var temporary: Bool { source.id == "paste" }
  public var family: String? {
    guard kind == "pdf" else { return nil }
    return url.deletingPathExtension().lastPathComponent.lowercased()
      .replacingOccurrences(
        of: #"(?i)(\s*\(\d+\)|[ _-]+(copy|副本)( \d+)?)$"#, with: "", options: .regularExpression)
  }
  public static func acceptsName(_ url: URL) -> Bool {
    let name = url.lastPathComponent
    return !name.hasPrefix(".") && !name.hasPrefix("~$")
      && !["crdownload", "download", "part", "partial", "tmp", "opdownload", "filepart", "icloud"]
        .contains(url.pathExtension.lowercased())
  }
  public init?(source: Source, url: URL) {
    guard Self.acceptsName(url),
      url.deletingLastPathComponent().standardizedFileURL.path == source.url.path,
      let s = Stamp.read(url)
    else { return nil }
    let fresh = URL(fileURLWithPath: url.path)
    guard
      let attrs = try? fresh.resourceValues(forKeys: [
        .isHiddenKey, .isPackageKey, .isAliasFileKey, .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
      ]),
      attrs.isHidden != true, attrs.isPackage != true, attrs.isAliasFile != true,
      attrs.isUbiquitousItem != true || attrs.ubiquitousItemDownloadingStatus == .current
    else { return nil }
    self.source = source
    self.url = URL(fileURLWithPath: url.path, isDirectory: false)
    stamp = s
    let ext = url.pathExtension.lowercased()
    if let type = UTType(filenameExtension: ext), !type.isDynamic {
      kind = type.conforms(to: .pdf) ? "pdf" : type.conforms(to: .image) ? "image" : type.identifier
    } else {
      kind = nil
    }
  }
  public func valid() -> Bool { source.valid && File(source: source, url: url) == self }
  public func event(
    _ revision: UInt64, at: Int64, action: String, group: String? = nil, session: String? = nil
  ) -> JSON {
    var e: JSON = [
      "id": id, "sourceId": source.id, "eventId": "\(id)-\(revision)", "revision": revision,
      "kind": action, "at": at, "mtime": stamp.modified, "sizeBytes": stamp.size,
      "availability": true, "evidence": action == "snapshot" ? "unknown-v1" : "observed-v1",
    ]
    e["fileKind"] = kind
    e["group"] = group
    e["generatedIn"] = session
    return e
  }
}
public func scan(_ s: Source) -> [File]? {
  guard s.valid,
    let urls = try? FileManager.default.contentsOfDirectory(
      at: s.url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
  else { return nil }
  return urls.compactMap { url in autoreleasepool { File(source: s, url: url) } }
}

public struct Candidate {
  public let file: File, pick: Pick
}
/// Owned by the index queue. Tombstones never survive a reset.
public final class Catalog {
  // Keep a buffer in the index beyond the recent files available to browse.
  public static let recentLimit = 100
  var engine = Engine(), files: [String: File] = [:], groups: [String: String] = [:]
  var generation: UInt64 = 0
  var pastes: [String: (File, String)] = [:]
  public init() {}
  public func importImage(_ file: File, session: String) { pastes[file.id] = (file, session) }
  public func remove(_ file: File) { pastes.removeValue(forKey: file.id) }
  public func replace(
    _ incoming: [File], observed: [String: Int64] = [:], session: String, now: Int64 = millis()
  )
    throws -> [Candidate]
  {
    generation += 1
    pastes = pastes.filter { $0.value.0.valid() }
    let next = Dictionary(
      (incoming + pastes.values.map { $0.0 }).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var events = [JSON]()
    func flush() throws {
      guard !events.isEmpty else { return }
      try autoreleasepool { _ = try engine.call(["events": events]) }
      events.removeAll(keepingCapacity: true)
    }
    // If any batch fails, discard the partial engine. Rebuild conservatively
    // from a snapshot on the next sweep rather than publishing incomplete state.
    var committed = false
    defer {
      if !committed {
        engine = Engine()
        files.removeAll()
      }
    }
    for f in files.values where next[f.id] == nil {
      events.append(f.event(generation, at: now, action: "removed"))
      if events.count == 32 { try flush() }
    }
    for f in next.values where f != files[f.id] {
      let old = files[f.id]
      let action: String
      if f.temporary {
        action = "paste"
      } else if let old,
        old.url != f.url && old.stamp.modified == f.stamp.modified && old.stamp.size == f.stamp.size
      {
        action = "moved"
      } else if observed[f.id] != nil {
        action = old == nil ? "added" : "changed"
      } else {
        action = "snapshot"
      }
      var token: String?
      if let name = f.family {
        if groups[name] == nil { groups[name] = UUID().uuidString }
        token = groups[name]
      }
      // Backfilling a vacated slot from the same directory is not a new save.
      let at = min(now, observed[f.id] ?? now)
      events.append(
        f.event(generation, at: at, action: action, group: token, session: pastes[f.id]?.1))
      if events.count == 32 { try flush() }
    }
    try flush()
    let result = try engine.rank(
      query: [
        "sessionId": session, "revision": generation, "now": now, "limit": Self.recentLimit,
        "trigger": "manual",
        "policy": "recent-v2",
      ])
    guard result.sessionId == session, result.revision == generation else { throw Failure.changed }
    committed = true
    files = next
    return result.items.compactMap { p in next[p.id].map { Candidate(file: $0, pick: p) } }
  }
}
