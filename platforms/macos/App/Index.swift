import AppKit
import CoreServices
import Shared

struct Grant: Codable {
  var id = UUID().uuidString
  var enabled = true
  var data: Data
  var key: String
  // v0.9.0 explicitly promised a single level. Missing keys keep that scope.
  private var subfolders: Bool?
  var includesSubfolders: Bool {
    get { subfolders ?? false }
    set { subfolders = newValue }
  }
  init?(_ url: URL, includesSubfolders: Bool = true) {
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
  enum Scope { case folder, subtree }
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
        if context.recursive && !hint.gap {
          let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue()
          if let names = array as? [String], names.count == count {
            let structural = UInt32(
              kFSEventStreamEventFlagItemCreated
                | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
            for i in 0..<count {
              if flags[i] & UInt32(kFSEventStreamEventFlagItemIsDir) != 0 {
                if flags[i] & structural != 0 { hint.changes[names[i]] = .subtree }
              } else {
                let path = (names[i] as NSString).deletingLastPathComponent
                if hint.changes[path] == nil { hint.changes[path] = .folder }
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
final class Index {
  let queue = DispatchQueue(
    label: "app.quickattach.files", qos: .userInitiated, autoreleaseFrequency: .workItem)
  private var sources = [Source](), watch = [Watch](), catalog = Catalog()
  private var live = Set<String>(), missing = Set<String>(), pool = [File]()
  private var ticket = 0, epoch = 0, session = UUID().uuidString
  private var prior = [String: Stamp]()
  private var observed = [String: Int64]()
  private var sweeping = false
  private var scanPending = false
  private var recursive = Set<String>(), rootKeys = Set<String>()
  private var changes = [String: [String: Watch.Scope]]()
  private var truncated = Set<String>()
  private var fullScan = false
  private var lastFullCount = 0
  private var scanLease = Progress(totalUnitCount: 1)
  private var currentLease = Progress(totalUnitCount: 1)
  private var pastePending = false
  var update: (([Candidate], Set<String>, Int, String, Bool) -> Void)?
  func configure(_ grants: [Grant], epoch: Int, clear: Bool = false) {
    // A pause or removal must interrupt a large tree walk even if it is
    // currently occupying the serial index queue.
    scanLease.cancel()
    let lease = Progress(totalUnitCount: 1)
    scanLease = lease
    queue.async { [self] in
      self.ticket += 1
      self.currentLease = lease
      self.recursive = Set(grants.filter { $0.enabled && $0.includesSubfolders }.map(\.id))
      self.rootKeys = Set(grants.map(\.key))
      self.changes = [:]
      self.truncated = []
      self.fullScan = false
      self.lastFullCount = 0
      self.epoch = epoch
      self.watch = []
      self.sources = []
      self.pool = []
      self.prior = [:]
      self.observed = [:]
      self.live = []
      self.missing = []
      self.sweeping = false
      self.scanPending = false
      self.catalog = Catalog()
      self.pastePending = false
      if clear { return }
      for g in grants where g.enabled {
        guard let s = g.resolve() else {
          self.missing.insert(g.id)
          continue
        }
        self.sources.append(s)
        let w = Watch(s.url, self.queue, recursive: g.includesSubfolders) { [weak self] hint in
          guard let self, self.epoch == epoch else { return }
          if hint.gap {
            self.schedule(snapshot: true)
            return
          }
          if !self.sweeping { self.live.insert(g.id) }
          if g.includesSubfolders && !self.fullScan {
            for (path, scope) in hint.changes {
              if path == s.url.path && scope == .folder { continue }
              // Large bursts or another spelling of the same volume need
              // reconciliation from the grant, never an unverified path.
              guard path.hasPrefix(s.url.path + "/"), (self.changes[g.id]?.count ?? 0) < 512 else {
                self.fullScan = true
                break
              }
              if self.changes[g.id]?[path] != .subtree {
                self.changes[g.id, default: [:]][path] = scope
              }
            }
          }
          self.schedule()
        }
        self.watch.append(w)
      }
      self.schedule(snapshot: true)
    }
  }
  func wake() { queue.async { self.schedule(snapshot: true) } }
  // An explicit open can recover a missed event. Unlike waking from sleep,
  // it must not clear evidence from a save that is still settling.
  func reconcile(full: Bool = false) {
    queue.async {
      guard !self.sources.isEmpty else { return }
      if full { self.fullScan = true }
      self.schedule()
    }
  }
  func open(_ session: String) {
    queue.async {
      self.session = session
      self.publish()
      if !self.sources.isEmpty { self.schedule() }
    }
  }
  func add(_ f: File, session: String, epoch: Int) {
    queue.async { [self] in
      guard self.epoch == epoch, self.session == session else { return }
      self.catalog.importImage(f, session: session)
      self.pastePending = true
      self.publish()
    }
  }
  func remove(_ f: File) {
    queue.async {
      self.catalog.remove(f)
      self.pastePending = true
      self.publish()
    }
  }
  // The first pass needs only filesystem metadata. Keep type and cloud
  // lookups out of the per-file loop for large directories.
  private struct Sample: Equatable {
    let source: Source
    let url: URL
    let stamp: Stamp
  }
  private typealias Samples = [String: Sample]

  private func schedule(snapshot: Bool = false) {
    // Additional events join the current sample instead of pushing its
    // deadline out. Changes during verification get another stability check.
    guard snapshot || !scanPending else { return }
    scanPending = true
    ticket += 1
    let token = ticket
    if snapshot {
      fullScan = true
      live = []
      sweeping = true
    }
    queue.async { [self] in
      guard ticket == token, !currentLease.isCancelled else { return }
      verify(autoreleasepool { read() }, token: token)
    }
  }

  private func verify(_ before: Samples, token: Int) {
    queue.asyncAfter(deadline: .now() + 0.11) { [self] in
      guard ticket == token, !currentLease.isCancelled else { return }
      let after = autoreleasepool { read() }
      guard !currentLease.isCancelled else { return }
      let stable = after.filter { before[$0.key] == $0.value }
      let now = millis()
      observed = observed.filter { stable[$0.key] != nil }
      for (id, entry) in stable where prior[id] != entry.stamp {
        observed[id] = live.contains(entry.source.id) ? now : nil
      }
      if (fullScan || recursive.isEmpty) && after.count == stable.count {
        prior = stable.mapValues { $0.stamp }
        lastFullCount = prior.count
      } else {
        // Remember stamps for cold descendants, but retain neither their
        // names nor URLs between scans.
        for (id, item) in stable { prior[id] = item.stamp }
      }
      if fullScan { truncated.removeAll() }
      pool = autoreleasepool { candidates(stable, now: now) }
      publish()
      if after.count != stable.count {
        // Reuse this sample. A burst of writes shouldn't require starting
        // two more directory scans from scratch after each change.
        verify(after, token: token)
      } else {
        live = []
        sweeping = false
        scanPending = false
        changes = [:]
        // If a batch deletion exhausted a capped source, refill from its
        // older branches without requiring a second filesystem event.
        let refill =
          !fullScan
          && truncated.contains { id in
            pool.lazy.filter { $0.source.id == id }.prefix(Catalog.recentLimit).count
              < Catalog.recentLimit
          }
        fullScan = refill || prior.count > lastFullCount + 1024
        if refill { schedule() }
      }
    }
  }

  private func candidates(_ stable: Samples, now: Int64) -> [File] {
    var result = [File]()
    for group in Dictionary(grouping: stable.values, by: { $0.source.id }).values {
      // Match recent-v2's order before trimming the per-folder pool.
      let ordered = group.sorted { a, b in
        let t = min(now, observed[a.stamp.key] ?? a.stamp.modified)
        let u = min(now, observed[b.stamp.key] ?? b.stamp.modified)
        if t != u { return t > u }
        let m = min(now, a.stamp.modified)
        let n = min(now, b.stamp.modified)
        return m == n ? a.stamp.key < b.stamp.key : m > n
      }
      var remaining = 200
      for item in ordered {
        // Only fully validated files enter the Rust catalog. Backfill from
        // older rows when a high-ranked file is unavailable or has changed.
        guard let file = File(source: item.source, url: item.url),
          file.stamp == item.stamp
        else { continue }
        result.append(file)
        remaining -= 1
        if remaining == 0 {
          if recursive.contains(item.source.id) { truncated.insert(item.source.id) }
          break
        }
      }
    }
    return result
  }

  private func read() -> Samples {
    var all = Samples()
    var visited = Set<String>()
    let lease = currentLease
    func record(_ folder: Source, _ url: URL, _ stamp: Stamp) {
      if all[stamp.key] == nil {
        all[stamp.key] = Sample(source: folder, url: url, stamp: stamp)
      }
    }
    for (i, source) in sources.enumerated() {
      let tree = FolderTree(root: source, otherRoots: rootKeys)
      let nested = recursive.contains(source.id)
      let cancelled = { lease.isCancelled }
      let rescan = fullScan || watch[i].stream == nil
      guard tree.visit(source, recursive: rescan && nested, cancelled: cancelled, file: record)
      else {
        missing.insert(source.id)
        live.remove(source.id)
        continue
      }
      if watch[i].stream != nil { missing.remove(source.id) } else { missing.insert(source.id) }
      guard nested && !rescan, let hints = changes[source.id] else { continue }
      var covered = [String]()
      for path in hints.keys.sorted() {
        guard !cancelled(), !covered.contains(where: { path.hasPrefix($0) }),
          let folder = tree.directory(at: path), visited.insert(folder.key).inserted
        else {
          continue
        }
        let subtree = hints[path] == .subtree
        if subtree { covered.append(path + "/") }
        _ = tree.visit(folder, recursive: subtree, cancelled: cancelled, file: record)
      }
    }
    // Recheck the hot set, without walking unrelated branches on every save.
    if !fullScan && !recursive.isEmpty {
      let groups = Dictionary(grouping: pool.filter { $0.source.isNested }, by: { $0.source.key })
      for (key, files) in groups where !visited.contains(key) {
        guard let parent = files.first?.source, parent.valid else { continue }
        for file in files {
          if let stamp = Stamp.read(file.url) { record(parent, file.url, stamp) }
        }
      }
    }
    return all
  }
  private func publish() {
    let e = epoch
    let p = pastePending
    let origin = session
    pastePending = false
    let ranked = try? catalog.replace(pool, observed: observed, session: session)
    let errors = ranked == nil ? missing.union(["core"]) : missing
    DispatchQueue.main.async { self.update?(ranked ?? [], errors, e, origin, p) }
  }
}
