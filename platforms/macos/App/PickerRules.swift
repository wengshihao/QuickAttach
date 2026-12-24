import Foundation
import Shared

/// Use only the exact local directory and file identity verified for this click.
enum PickerRules {
  // Picker worker only. A save can land between rendering and mouse-up.
  // Wait for two matching samples of the very same file before starting
  // navigation. Never transfer a click to a path replacement or a link.
  static func stableVersion(of file: File, valid: () -> Bool) -> File? {
    guard valid() else { return nil }
    if file.valid() { return file }
    guard !file.temporary else { return nil }
    var previous: File?
    for attempt in 0..<5 {
      if attempt > 0 { Thread.sleep(forTimeInterval: 0.11) }
      guard valid(), file.source.valid, let current = File(source: file.source, url: file.url),
        current.id == file.id, current.url == file.url
      else { return nil }
      if previous == current { return current }
      previous = current
    }
    return nil
  }

  static func directory(_ file: File) -> String? {
    let folder = file.source.url.standardizedFileURL
    guard folder.isFileURL, folder.path != "/", file.valid(),
      file.url.deletingLastPathComponent().standardizedFileURL.path == folder.path,
      !folder.path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
      folder.resolvingSymlinksInPath().path == folder.path
    else { return nil }
    return folder.path + "/"
  }

  static func matches(_ row: URL, file: File) -> Bool {
    guard DirectoryRoute.local(row), !row.hasDirectoryPath,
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
  case downloads, desktop, documents
  var title: String {
    switch self {
    case .downloads: return L("Downloads")
    case .desktop: return L("Desktop")
    case .documents: return L("Documents")
    }
  }
  var symbol: String {
    switch self {
    case .downloads: return "arrow.down.circle"
    case .desktop: return "menubar.dock.rectangle"
    case .documents: return "doc.text"
    }
  }
  var folder: URL? {
    let directory: FileManager.SearchPathDirectory
    switch self {
    case .downloads: directory = .downloadsDirectory
    case .desktop: directory = .desktopDirectory
    case .documents: directory = .documentDirectory
    }
    return FileManager.default.urls(for: directory, in: .userDomainMask).first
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
