import Foundation
import Shared

/// The system picker is a separate process. Only an absolute, local, exact
/// directory is allowed in Go To Folder. Never substitute the target file.
enum PickerRules {
  static func directory(_ file: File) -> String? {
    let folder = file.source.url.standardizedFileURL
    guard folder.isFileURL, folder.path != "/", file.valid(),
      file.url.deletingLastPathComponent().standardizedFileURL.path == folder.path,
      !folder.path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
      folder.resolvingSymlinksInPath().path == folder.path
    else { return nil }
    return folder.path + "/"
  }

  static func exactDirectory(_ path: String?, _ folder: String) -> Bool {
    guard let path, folder.hasPrefix("/"), folder.hasSuffix("/"), folder.count > 1 else {
      return false
    }
    return path == folder || path == String(folder.dropLast())
  }

  // Retarget-only menu items can be title-only. A unique name may move the
  // picker, but only matches() can authorize a selection after that move.
  static func destination(_ folder: URL, options: [(String, URL?)]) -> Int? {
    let exact = options.indices.filter { i in
      guard let url = options[i].1, url.isFileURL, [nil, "", "localhost"].contains(url.host) else {
        return false
      }
      return url.standardizedFileURL.path == folder.standardizedFileURL.path
    }
    if let index = exact.first { return index }
    var labels = FolderRoute.forDirectory(folder).names
    labels.insert(folder.lastPathComponent)
    let byName = options.indices.filter { labels.contains(options[$0].0) }
    guard byName.count == 1, let index = byName.first, options[index].1 == nil else { return nil }
    return index
  }

  static func matches(_ row: URL, file: File) -> Bool {
    guard row.isFileURL, [nil, "", "localhost"].contains(row.host), !row.hasDirectoryPath,
      row.standardizedFileURL.path == file.url.standardizedFileURL.path,
      row.deletingLastPathComponent().standardizedFileURL.path == file.source.url.path
    else { return false }
    return Stamp.read(row) == file.stamp && file.source.valid
  }

  static func eligible(_ file: File, grants: [Grant]) -> Bool {
    if file.temporary { return true }
    let source = file.source
    guard let grant = grants.first(where: { $0.id == source.id }),
      grant.enabled, grant.key == source.rootKey
    else { return false }
    if !source.isNested { return true }
    // A newly added child grant supersedes a previously rendered row,
    // including when that child is paused.
    return grant.includesSubfolders && !grants.contains { source.passesThroughSubfolder($0.key) }
  }
}

enum SourcePreset: Int, CaseIterable {
  case downloads, desktop
  var title: String { self == .downloads ? L("Downloads") : L("Desktop") }
  var symbol: String { self == .downloads ? "arrow.down.circle" : "menubar.dock.rectangle" }
  var folder: URL? {
    FileManager.default.urls(
      for: self == .downloads ? .downloadsDirectory : .desktopDirectory, in: .userDomainMask
    ).first
  }
}

// Localized sidebar labels are used only for the actual system
// folders, never for an unrelated directory with the same final component.
enum FolderRoute: String {
  case downloads, desktop, custom
  var systemURL: URL? {
    switch self {
    case .desktop: return SourcePreset.desktop.folder
    case .downloads: return SourcePreset.downloads.folder
    case .custom: return nil
    }
  }
  var names: Set<String> {
    switch self {
    case .desktop: return ["桌面", "Desktop"]
    case .downloads: return ["下载", "下載", "Downloads"]
    case .custom: return []
    }
  }
  static func forDirectory(_ url: URL) -> FolderRoute {
    let p = url.standardizedFileURL.path
    if p == SourcePreset.downloads.folder?.standardizedFileURL.path { return .downloads }
    if p == SourcePreset.desktop.folder?.standardizedFileURL.path { return .desktop }
    return .custom
  }
}
