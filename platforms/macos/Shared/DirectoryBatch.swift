import Bridge
import Darwin
import Foundation

/// Darwin packs the requested metadata in attribute order, aligned to four bytes.
/// Never expose the buffer beyond a batch or accept a partially decoded directory.
public struct DirectoryEntry {
  public let name: String
  public let stamp: Stamp?  // Directories still go through Source.child.

  private static let common: UInt32 = {
    var bits = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_ERROR | ATTR_CMN_NAME)
    bits |= UInt32(ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_CRTIME)
    bits |= UInt32(ATTR_CMN_MODTIME | ATTR_CMN_CHGTIME | ATTR_CMN_FLAGS)
    return bits | UInt32(ATTR_CMN_USERACCESS | ATTR_CMN_FILEID)
  }()

  /// nil tells the caller to use the original Foundation enumeration, including
  /// on volumes that don't implement one of these attributes.
  public static func list(_ folder: Source, cancelled: () -> Bool) -> [Self]? {
    let fd = open(folder.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, Stamp(info).key == folder.key else { return nil }
    var request = attrlist()
    request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    request.commonattr = common
    request.fileattr = UInt32(ATTR_FILE_DATALENGTH)
    let capacity = 64 * 1024
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 8)
    defer { storage.deallocate() }
    let bytes = storage.initializeMemory(as: UInt8.self, repeating: 0)
    // Attribute order and bounds are checked in the macOS Rust adapter.
    // An output row cannot be smaller than the requested fixed attributes.
    let records = UnsafeMutableBufferPointer<QADarwinEntry>.allocate(capacity: capacity / 108)
    defer { records.deallocate() }
    var entries = [Self]()
    while !cancelled() {
      let count = getattrlistbulk(
        fd, &request, storage.baseAddress!, capacity, UInt64(FSOPT_PACK_INVAL_ATTRS))
      if count == 0 { return entries }
      guard count > 0, count <= records.count else { return nil }
      let used = qa_macos_records(
        bytes.baseAddress, capacity, Int(count), common, request.fileattr,
        UInt32(UF_HIDDEN | 0x4000_0000), UInt32(R_OK), records.baseAddress)
      guard (0...Int(count)).contains(used) else { return nil }
      for i in 0..<used {
        if i.isMultiple(of: 128) && cancelled() { return nil }
        let row = records[i]
        guard
          let name = String(
            bytes: bytes[row.name_offset..<(row.name_offset + row.name_length)], encoding: .utf8)
        else { return nil }
        guard File.acceptsBasename(name) else { continue }
        let stamp: Stamp? =
          row.directory != 0
          ? nil
          : Stamp(
            device: row.device, inode: row.inode,
            birth: timespec(tv_sec: Int(row.birth), tv_nsec: Int(row.birth_ns)),
            modified: timespec(tv_sec: Int(row.modified), tv_nsec: Int(row.modified_ns)),
            changed: timespec(tv_sec: Int(row.changed), tv_nsec: Int(row.changed_ns)),
            size: row.size)
        entries.append(Self(name: name, stamp: stamp))
      }
    }
    return nil
  }
}
