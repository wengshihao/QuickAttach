import Foundation
import Shared

/// A finite chain of actual ancestors. No concatenation of displayed names,
/// no recursive enumeration of the disk and no opening the candidate itself.
struct DirectoryRoute {
  let folders: [URL]
  var destination: URL { folders[folders.count - 1] }

  init?(_ file: File) {
    guard PickerRules.directory(file) != nil else { return nil }
    let folder = file.source.url
    let volume = try? folder.resourceValues(forKeys: [.volumeURLKey]).volume
    self.init(destination: folder, volume: volume)
  }

  init?(destination: URL, volume: URL?) {
    guard Self.local(destination), destination.path != "/",
      destination.standardizedFileURL.path == destination.path
    else { return nil }
    var paths = [destination]
    var current = destination
    while current.path != "/" && current.path != volume?.path {
      let parent = current.deletingLastPathComponent()
      guard current.path != parent.path, paths.count < 64 else { return nil }
      paths.append(parent)
      current = parent
    }
    folders = paths.reversed()
  }

  static func local(_ url: URL) -> Bool {
    url.isFileURL && [nil, "", "localhost"].contains(url.host)
      && url.query == nil && url.fragment == nil && url.path.hasPrefix("/")
      && !url.path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  func index(of url: URL) -> Int? {
    guard Self.local(url), url.standardizedFileURL.path == url.path else { return nil }
    return folders.firstIndex { $0.path == url.path }
  }

  func commonAncestor(of origin: URL) -> Int? {
    guard Self.local(origin), origin.standardizedFileURL.path == origin.path else { return nil }
    let components = origin.pathComponents
    return folders.lastIndex { components.starts(with: $0.pathComponents) }
  }

  static func restoredSelection(_ item: URL, prior: URL?, origin: URL?, parent: URL) -> Bool {
    guard local(item), item.path == item.standardizedFileURL.path,
      item.deletingLastPathComponent().path == parent.path
    else { return false }
    if let prior, local(prior), item.path == prior.path { return true }
    guard item.hasDirectoryPath, let origin, local(origin),
      origin.path == origin.standardizedFileURL.path
    else { return false }
    return origin.pathComponents.starts(with: item.pathComponents)
  }

  /// Only the immediate next directory may receive the system's folder action.
  /// Revalidate this identity immediately before performing the action.
  func directoryKey(_ item: URL, after i: Int) -> String? {
    guard folders.indices.contains(i), folders.indices.contains(i + 1),
      item.hasDirectoryPath, index(of: item) == i + 1,
      item.deletingLastPathComponent().path == folders[i].path,
      !item.lastPathComponent.hasPrefix("."),
      item.resolvingSymlinksInPath().path == item.path,
      let stamp = Stamp.read(item, directory: true),
      let values = try? item.resourceValues(forKeys: [
        .isDirectoryKey, .isPackageKey, .isAliasFileKey, .isSymbolicLinkKey,
      ]),
      values.isDirectory == true, values.isPackage == false,
      values.isAliasFile != true, values.isSymbolicLink != true
    else { return nil }
    return stamp.key
  }

  /// Sidebar anchors can be an exact URL or a unique localized directory
  /// label. The first child URL is the independent proof of the actual location.
  func labels(at index: Int) -> Set<String> {
    let folder = folders[index]
    var result = FolderRoute.forDirectory(folder).names
    if folder.path != "/" { result.insert(folder.lastPathComponent) }
    if let name = try? folder.resourceValues(forKeys: [.localizedNameKey]).localizedName {
      result.insert(name)
    }
    if index == 0, let name = try? folder.resourceValues(forKeys: [.volumeNameKey]).volumeName {
      result.insert(name)
    }
    result.remove("")
    return result
  }

  func anchor(options: [(String, URL?)]) -> (row: Int, level: Int)? {
    for i in folders.indices.reversed() {
      if let exact = options.firstIndex(where: { option in
        guard let url = option.1 else { return false }
        return index(of: url) == i
      }) {
        return (exact, i)
      }
      let names = labels(at: i)
      let rows = options.indices.filter { options[$0].1 == nil && names.contains(options[$0].0) }
      if rows.count == 1 { return (rows[0], i) }
    }
    return nil
  }
}
