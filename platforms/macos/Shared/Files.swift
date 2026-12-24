import Bridge
import Darwin
import Foundation
import UniformTypeIdentifiers

public struct Stamp: Equatable {
  /// Keep cold entries numeric. Only materialize the protocol ID for a
  /// candidate, a directory check, or the deterministic final tie break.
  public struct Identity: Hashable {
    let device: dev_t, inode: ino_t, seconds: Int, nanoseconds: Int
  }
  public let identity: Identity
  public var key: String {
    "\(identity.device).\(identity.inode).\(identity.seconds).\(identity.nanoseconds)"
  }
  public let size: Int64, modified: Int64
  let mtimeNS: Int, change: Int, changeNS: Int
  init(_ st: stat) {
    self.init(
      device: st.st_dev, inode: st.st_ino, birth: st.st_birthtimespec,
      modified: st.st_mtimespec, changed: st.st_ctimespec, size: st.st_size)
  }
  init(
    device: dev_t, inode: ino_t, birth: timespec, modified: timespec, changed: timespec,
    size: Int64
  ) {
    identity = Identity(
      device: device, inode: inode, seconds: birth.tv_sec, nanoseconds: birth.tv_nsec)
    self.size = size
    self.modified = Int64(modified.tv_sec) * 1000 + Int64(modified.tv_nsec / 1_000_000)
    mtimeNS = modified.tv_nsec
    change = changed.tv_sec
    changeNS = changed.tv_nsec
  }
  // Absolute locations remain with the native adapter. The index receives
  // only the metadata needed for comparisons and the recent-v2 tie break.
  public var opaqueID: QAIdentity {
    QAIdentity(
      device: identity.device, birth_ns: UInt32(identity.nanoseconds),
      inode: identity.inode, birth: Int64(identity.seconds))
  }
  public func sample(source: UInt32, stable: Bool, notified: Bool) -> QASample {
    return QASample(
      identity: opaqueID, modified: modified, size: size, mtime_ns: UInt32(mtimeNS),
      source: source, stable: stable ? 1 : 0, notified: notified ? 1 : 0)
  }
  public func sameContentStamp(as other: Stamp) -> Bool {
    identity == other.identity && size == other.size && modified == other.modified
      && mtimeNS == other.mtimeNS
  }
  public static func read(_ url: URL, directory: Bool = false) -> Stamp? {
    var s = stat()
    let path = url.path
    guard lstat(path, &s) == 0, s.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
      (s.st_flags & UInt32(UF_HIDDEN | 0x4000_0000)) == 0, access(path, R_OK) == 0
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
  private func verify(_ check: (URL, String) -> Bool) -> Bool {
    for ancestor in ancestors {
      guard check(ancestor.url, ancestor.key) else { return false }
    }
    return check(url, key)
  }
  public var valid: Bool {
    verify { Stamp.read($0, directory: true)?.key == $1 }
  }

  /// Share checks for common ancestors of cached rows within one sample.
  /// Never retain across samples, directory walks or user actions.
  public struct ValidationPass {
    private var verified = [URL: String]()
    public init() {}
    public mutating func accepts(_ source: Source) -> Bool {
      source.verify { url, key in
        if let seen = verified[url] { return key == seen }
        guard Stamp.read(url, directory: true)?.key == key else { return false }
        verified[url] = key
        return true
      }
    }
  }
}
/// Immutable snapshot. Reused snapshots share their path, identity and folder chain.
public final class File: Equatable {
  public static func == (a: File, b: File) -> Bool {
    a === b || (a.stamp == b.stamp && a.url == b.url && a.source == b.source && a.kind == b.kind)
  }
  public let source: Source, url: URL, stamp: Stamp, kind: String?
  public let isCloudItem: Bool
  public let id: String
  public let name: String, path: String
  public var temporary: Bool { source.id == "paste" }
  private static let copySuffix = try! NSRegularExpression(
    pattern: #"(?i)(\s*\(\d+\)|[ _-]+(copy|副本)( \d+)?)$"#)
  public var family: String? {
    guard kind == "pdf" else { return nil }
    let stem = url.deletingPathExtension().lastPathComponent.lowercased()
    return Self.copySuffix.stringByReplacingMatches(
      in: stem, range: NSRange(stem.startIndex..., in: stem), withTemplate: "")
  }
  public static func acceptsName(_ url: URL) -> Bool {
    acceptsBasename(url.lastPathComponent)
  }
  static func acceptsBasename(_ name: String) -> Bool {
    guard !name.hasPrefix("."), !name.hasPrefix("~$") else { return false }
    let bytes = name.utf8
    guard let dot = bytes.lastIndex(of: 46) else { return true }
    let ext = bytes[bytes.index(after: dot)...]
    guard (3...10).contains(ext.count) else { return true }
    switch String(decoding: ext, as: UTF8.self).lowercased() {
    case "crdownload", "download", "part", "partial", "tmp", "opdownload", "filepart", "icloud":
      return false
    default: return true
    }
  }
  public init?(source: Source, url: URL) {
    guard Self.acceptsName(url),
      url.deletingLastPathComponent().standardizedFileURL.path == source.url.path,
      let s = Stamp.read(url)
    else { return nil }
    path = url.path
    name = url.lastPathComponent
    let fresh = URL(fileURLWithPath: path, isDirectory: false)
    guard
      let attrs = try? fresh.resourceValues(forKeys: [
        .isHiddenKey, .isPackageKey, .isAliasFileKey, .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
      ]),
      attrs.isHidden != true, attrs.isPackage != true, attrs.isAliasFile != true,
      attrs.isUbiquitousItem != true || attrs.ubiquitousItemDownloadingStatus == .current
    else { return nil }
    isCloudItem = attrs.isUbiquitousItem == true
    self.source = source
    self.url = URL(fileURLWithPath: path, isDirectory: false)
    stamp = s
    id = s.key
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
