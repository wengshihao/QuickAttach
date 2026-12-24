import Foundation
import Shared

/// Event paths are hints, never a grant. Only walk real children of the
/// selected root. A separately configured child (even a paused one) owns its
/// own scope, so an ancestor cannot silently enable it.
struct FolderTree {
  let root: Source
  let otherRoots: Set<String>

  func child(_ url: URL, of parent: Source) -> Source? {
    guard let next = parent.child(url), !otherRoots.contains(next.key) else { return nil }
    return next
  }

  func directory(at path: String) -> Source? {
    guard path.hasPrefix(root.url.path + "/"), root.valid else { return nil }
    var parent = root
    for component in path.dropFirst(root.url.path.count + 1).split(separator: "/") {
      guard !component.hasPrefix(".") else { return nil }
      let url = parent.url.appendingPathComponent(String(component), isDirectory: true)
      guard let next = child(url, of: parent) else { return nil }
      parent = next
    }
    return parent
  }

  // Iterative walk. Never enqueue siblings via a link, package, mount point
  // or an untrusted notification. Only metadata is read during discovery.
  func visit(
    _ start: Source, recursive: Bool, cancelled: () -> Bool,
    file: (Source, URL, Stamp) -> Void
  ) -> Bool {
    visitNames(start, recursive: recursive, cancelled: cancelled) { parent, name, stamp in
      file(parent, parent.url.appendingPathComponent(name, isDirectory: false), stamp)
    }
  }

  func visitNames(
    _ start: Source, recursive: Bool, cancelled: () -> Bool,
    file: (Source, String, Stamp) -> Void
  ) -> Bool {
    var pending = [start]
    while let folder = pending.popLast() {
      guard !cancelled() else { return false }
      let listed = autoreleasepool { () -> Bool in
        guard folder.valid else { return false }
        if let entries = DirectoryEntry.list(folder, cancelled: cancelled) {
          for (i, entry) in entries.enumerated() {
            if i.isMultiple(of: 128) && cancelled() { return false }
            if let stamp = entry.stamp {
              file(folder, entry.name, stamp)
            } else if recursive,
              let sub = child(
                folder.url.appendingPathComponent(entry.name, isDirectory: true), of: folder)
            {
              pending.append(sub)
            }
          }
          return true
        }
        guard !cancelled(), folder.valid,
          let urls = try? FileManager.default.contentsOfDirectory(
            at: folder.url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return false }
        for (i, url) in urls.enumerated() {
          if i.isMultiple(of: 128) && cancelled() { return false }
          guard File.acceptsName(url) else { continue }
          if let stamp = Stamp.read(url) {
            file(folder, url.lastPathComponent, stamp)
          } else if recursive, let subfolder = child(url, of: folder) {
            pending.append(subfolder)
          }
        }
        return true
      }
      if !listed && folder == start { return false }
    }
    return true
  }
}
