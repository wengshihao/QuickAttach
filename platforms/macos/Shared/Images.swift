import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public final class ImageStore {
  struct Record: Codable {
    let name: String, key: String
    var last: Double
  }
  let folder: URL, manifest: URL
  private var records = [Record]()
  private let lock = NSLock()
  public init(_ folder: URL) {
    self.folder = folder
    manifest = folder.appendingPathComponent("manifest.json")
    if Stamp.read(folder, directory: true) != nil, Stamp.read(manifest) != nil,
      let data = try? Data(contentsOf: manifest),
      let saved = try? JSONDecoder().decode([Record].self, from: data)
    {
      records = saved
    }
  }
  public static func check(width: Int, height: Int, size: Int) throws {
    guard size <= 64 * 1024 * 1024, width > 0, height > 0, width <= 40_000_000 / height else {
      throw Failure.limit
    }
  }
  func save() throws { try JSONEncoder().encode(records).write(to: manifest, options: .atomic) }
  public func make(_ bytes: Data, now: Double = Date().timeIntervalSince1970) throws -> File {
    guard bytes.count <= 64 * 1024 * 1024 else { throw Failure.limit }
    guard let src = CGImageSourceCreateWithData(bytes as CFData, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(
        src, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [String: Any],
      let w = props[kCGImagePropertyPixelWidth as String] as? Int,
      let h = props[kCGImagePropertyPixelHeight as String] as? Int
    else { throw Failure.decode }
    try Self.check(width: w, height: h, size: bytes.count)
    guard let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw Failure.decode }
    let png = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
    else { throw Failure.decode }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw Failure.decode }
    lock.lock()
    defer { lock.unlock() }
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard let source = Source(id: "paste", url: folder) else { throw Failure.permission }
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.dateFormat = "yyyyMMdd-HHmmss"
    let name =
      "QuickAttach-\(df.string(from:Date(timeIntervalSince1970:now)))-\(UUID().uuidString.prefix(12)).png"
    let url = folder.appendingPathComponent(name)
    let temp = folder.appendingPathComponent("." + UUID().uuidString)
    try (png as Data).write(to: temp, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: temp) }
    try FileManager.default.moveItem(at: temp, to: url)
    guard let file = File(source: source, url: url) else { throw Failure.invalid }
    records.append(Record(name: name, key: file.id, last: now))
    do { try save() } catch {
      records.removeLast()
      if file.valid() { unlink(url.path) }
      throw error
    }
    return file
  }
  public func retainFile(_ f: File, now: Double = Date().timeIntervalSince1970) throws {
    guard f.temporary else { return }
    lock.lock()
    defer { lock.unlock() }
    guard let i = records.firstIndex(where: { $0.key == f.id }) else { throw Failure.unavailable }
    records[i].last = max(now, records[i].last)
    try save()
  }
  public func clean(busy: Set<String> = [], now: Double = Date().timeIntervalSince1970) {
    lock.lock()
    defer { lock.unlock() }
    let fd = open(folder.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY)
    guard fd >= 0 else { return }
    defer { close(fd) }
    let old = records.count
    records.removeAll { item in
      guard !busy.contains(item.key), now - item.last >= 86400, item.name.hasPrefix("QuickAttach-"),
        item.name.hasSuffix(".png"), !item.name.contains("/"), !item.name.utf8.contains(0)
      else { return false }
      var s = stat()
      if fstatat(fd, item.name, &s, AT_SYMLINK_NOFOLLOW) != 0 { return errno == ENOENT }
      guard s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, Stamp(s).key == item.key else {
        return false
      }
      return unlinkat(fd, item.name, 0) == 0
    }
    if old != records.count { try? save() }
  }
}
