import AppKit
import CoreServices
import Shared

struct Grant: Codable {
  var id = UUID().uuidString
  var enabled = true
  var data: Data
  var key: String
  // A missing key predates the checkbox. Only an explicit opt-out means
  // top-level files only. Paused and removed sources stay out of the index.
  static let defaultSubfolders = true
  private var subfolders: Bool?
  var includesSubfolders: Bool {
    get { subfolders ?? Self.defaultSubfolders }
    set { subfolders = newValue }
  }
  init?(_ url: URL, includesSubfolders: Bool = Grant.defaultSubfolders) {
    guard
      let data = try? url.bookmarkData(
        options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
      let source = Source(id: id, url: url)
    else { return nil }
    self.data = data
    key = source.key
    subfolders = includesSubfolders
  }
  func resolve() -> Source? {
    var stale = false
    guard
      let u = try? URL(
        resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], relativeTo: nil,
        bookmarkDataIsStale: &stale),
      !stale, let s = Source(id: id, url: u), s.key == key
    else { return nil }
    return s
  }
}

/// FSEvents is advisory. A sweep after a gap cannot confer observed recency.
final class Watch {
  var stream: FSEventStreamRef?
  enum Scope { case item, subtree }
  struct Hint {
    var gap = false
    var changes = [String: Scope]()
  }
  final class Context {
    let recursive: Bool
    let onHint: (Hint) -> Void
    init(_ recursive: Bool, _ handler: @escaping (Hint) -> Void) {
      self.recursive = recursive
      onHint = handler
    }
  }
  init(_ url: URL, _ queue: DispatchQueue, recursive: Bool, _ notify: @escaping (Hint) -> Void) {
    let context = Context(recursive, notify)
    defer { withExtendedLifetime(context) {} }
    var ctx = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(context).toOpaque(),
      retain: { ptr in
        guard let ptr else { return nil }
        return UnsafeRawPointer(Unmanaged<Context>.fromOpaque(ptr).retain().toOpaque())
      },
      release: { ptr in
        if let ptr { Unmanaged<Context>.fromOpaque(ptr).release() }
      },
      copyDescription: nil)
    stream = FSEventStreamCreate(
      nil,
      { _, info, count, paths, flags, _ in
        guard let info else { return }
        let gap = UInt32(
          kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
        let context = Unmanaged<Context>.fromOpaque(info).takeUnretainedValue()
        var hint = Hint()
        hint.gap = (0..<count).contains { flags[$0] & gap != 0 }
        if !hint.gap {
          let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue()
          if let names = array as? [String], names.count == count {
            let structural = UInt32(
              kFSEventStreamEventFlagItemCreated
                | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
            for i in 0..<count {
              if flags[i] & UInt32(kFSEventStreamEventFlagItemIsDir) != 0 {
                if context.recursive && flags[i] & structural != 0 {
                  hint.changes[names[i]] = .subtree
                }
              } else {
                if hint.changes[names[i]] == nil { hint.changes[names[i]] = .item }
              }
            }
          } else {
            hint.gap = true
          }
        }
        context.onHint(hint)
      }, &ctx, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.035,
      UInt32(
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
          | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes))
    if let s = stream {
      FSEventStreamSetDispatchQueue(s, queue)
      if !FSEventStreamStart(s) {
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
      }
    }
  }
  deinit {
    if let s = stream {
      FSEventStreamStop(s)
      FSEventStreamInvalidate(s)
      FSEventStreamRelease(s)
    }
  }
}
