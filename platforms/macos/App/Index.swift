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
final class Index {
  let queue = DispatchQueue(
    label: "app.quickattach.files", qos: .userInitiated, autoreleaseFrequency: .workItem)
  private var sources = [Source](), watch = [Watch](), catalog = Catalog()
  private var missing = Set<String>(), pool = [File]()
  private var ticket = 0, epoch = 0, session = UUID().uuidString
  private var prior = [String: Stamp]()
  private var observed = [String: Int64]()
  private var priming = false
  private var activeGrants = [Grant]()
  private var audit: DispatchWorkItem?
  private var visible = false
  private var lastAudit = 0.0, started = 0.0, scanCost = 0.0
  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
  private var auditInterval: TimeInterval {
    // FSEvents drives normal saves. Reconcile silent gaps even when the
    // panel stays open. Back off for expensive trees and when hidden.
    let active = visible || !missing.isEmpty || watch.contains { $0.stream == nil }
    return max(active ? 3 : 180, scanCost * (active ? 20 : 100))
  }
  private var scanPending = false
  private var recursive = Set<String>(), rootKeys = Set<String>()
  private var changes = [String: [String: Watch.Scope]]()
  private var truncated = Set<String>()
  private var fullScan = false
  private var fullScanPending = false
  private var settling = [Sample]()
  private var lastFullCount = 0
  private var scanLease = Progress(totalUnitCount: 1)
  private var currentLease = Progress(totalUnitCount: 1)
  #if QA_PREVIEW
    // Test a missed filesystem notification without stopping the stream.
    var skipEventsForTest = false  // index queue only
  #endif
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
      self.fullScanPending = false
      self.settling = []
      self.lastFullCount = 0
      self.epoch = epoch
      self.watch = []
      self.sources = []
      self.pool = []
      self.prior = [:]
      self.observed = [:]
      self.audit?.cancel()
      self.audit = nil
      self.activeGrants = clear ? [] : grants.filter(\.enabled)
      self.lastAudit = 0
      self.scanCost = 0
      self.missing = []
      self.priming = false
      self.scanPending = false
      self.catalog = Catalog()
      self.pastePending = false
      if clear { return }
      self.connect()
      self.schedule(snapshot: true, prime: !self.recursive.isEmpty)
    }
  }

  // Install the streams before enumerating. Retry missing volumes and
  // failed streams without changing a grant, following a moved root or
  // prompting for more access.
  private func connect() {
    for g in activeGrants {
      let existing = sources.firstIndex { $0.id == g.id }
      if let existing, sources[existing].valid, watch[existing].stream != nil { continue }
      guard let s = g.resolve() else {
        missing.insert(g.id)
        continue
      }
      let epoch = self.epoch
      // FSEvents may report /private/var for a grant spelled /var. Map
      // only this verified root's prefix, never resolve an event's children.
      let prefix = s.url.path + "/"
      let physicalPrefix =
        realpath(s.url.path, nil).map { pointer in
          defer { free(pointer) }
          return String(cString: pointer) + "/"
        } ?? prefix
      let w = Watch(s.url, queue, recursive: g.includesSubfolders) { [weak self] hint in
        guard let self, self.epoch == epoch else { return }
        #if QA_PREVIEW
          if self.skipEventsForTest { return }
        #endif
        if hint.gap {
          self.schedule(snapshot: true)
          return
        }
        for (raw, scope) in hint.changes {
          let path =
            raw.hasPrefix(physicalPrefix) ? prefix + raw.dropFirst(physicalPrefix.count) : raw
          guard path.hasPrefix(prefix), (self.changes[g.id]?.count ?? 0) < 512 else {
            self.schedule(snapshot: true)
            return
          }
          if !g.includesSubfolders && (path as NSString).deletingLastPathComponent != s.url.path {
            continue
          }
          if self.changes[g.id]?[path] != .subtree {
            self.changes[g.id, default: [:]][path] = scope
          }
        }
        if self.changes[g.id] != nil { self.schedule() }
      }
      if let existing {
        sources[existing] = s
        watch[existing] = w
      } else {
        sources.append(s)
        watch.append(w)
      }
    }
  }

  private func planAudit() {
    audit?.cancel()
    guard !activeGrants.isEmpty, !currentLease.isCancelled, !fullScan else { return }
    let job = DispatchWorkItem { [weak self] in self?.requestScan(full: true) }
    audit = job
    queue.asyncAfter(deadline: .now() + max(0, lastAudit + auditInterval - uptime), execute: job)
  }

  func setVisible(_ value: Bool) {
    queue.async {
      guard self.visible != value else { return }
      self.visible = value
      self.planAudit()
    }
  }

  func wake() {
    queue.async {
      guard !self.activeGrants.isEmpty else { return }
      self.schedule(snapshot: true)
    }
  }

  private func requestScan(full: Bool) {
    guard !activeGrants.isEmpty else { return }
    if full {
      // Keep both stability samples at the same scope.
      if scanPending {
        if !fullScan { fullScanPending = true }
        return
      }
      fullScan = true
    }
    schedule()
  }

  func reconcile(full: Bool = false) {
    queue.async { self.requestScan(full: full) }
  }

  func open(_ session: String) {
    queue.async {
      self.session = session
      if !self.pool.isEmpty || !self.scanPending { self.publish() }
      self.requestScan(full: false)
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

  private func schedule(snapshot: Bool = false, prime: Bool = false) {
    // Additional events join the current sample instead of pushing its
    // deadline out. Changes during verification get another stability check.
    guard snapshot || !scanPending else { return }
    scanPending = true
    ticket += 1
    let token = ticket
    if snapshot {
      fullScan = true
      fullScanPending = false
      settling = []
      priming = prime
      changes = [:]
    }
    queue.async { [self] in
      guard ticket == token, !currentLease.isCancelled else { return }
      if fullScan {
        audit?.cancel()
        started = uptime
        if !priming { connect() }
      }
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
        // A chmod, Finder tag or other ctime-only change must not promote
        // an old document to the top of the list.
        if let old = prior[id], old.sameContentStamp(as: entry.stamp) { continue }
        let hints = changes[entry.source.id]
        guard let hints else {
          observed[id] = nil
          continue
        }
        let path = entry.source.url.path + "/" + entry.url.lastPathComponent
        let event =
          hints[path] != nil
          || hints.contains(where: {
            $0.value == .subtree && path.hasPrefix($0.key + "/")
          })
        observed[id] = event ? now : nil
      }
      if fullScan {
        prior = stable.mapValues { $0.stamp }
        lastFullCount = prior.count
      } else {
        // Remember stamps for cold descendants, but retain neither their
        // names nor URLs between scans.
        for (id, item) in stable { prior[id] = item.stamp }
      }
      if fullScan { truncated.removeAll() }
      pool = autoreleasepool { candidates(stable, now: now) }
      // Don't flash a false empty state between the shallow and deep passes.
      if !priming || !pool.isEmpty { publish() }
      if priming {
        // An ongoing top-level download must not starve discovery below it.
        priming = false
        scanPending = false
        schedule()
        return
      }
      if fullScan {
        lastAudit = uptime
        scanCost = max(0, lastAudit - started - 0.11)
        fullScan = false
      }
      settling = after.compactMap { stable[$0.key] == nil ? $0.value : nil }
      if !settling.isEmpty {
        // Retry just the unstable paths, even if they were found during
        // a full scan. Never walk the whole tree in a loop during a save.
        verify(after, token: token)
      } else {
        scanPending = false
        changes = [:]
        // If a batch deletion exhausted a capped source, refill from its
        // older branches without requiring a second filesystem event.
        let refill = truncated.contains { id in
          pool.lazy.filter { $0.source.id == id }.prefix(Catalog.recentLimit).count
            < Catalog.recentLimit
        }
        fullScan = refill || fullScanPending || prior.count > lastFullCount + 1024
        fullScanPending = false
        if fullScan { schedule() } else { planAudit() }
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
          truncated.insert(item.source.id)
          break
        }
      }
    }
    return result
  }

  private func read() -> Samples {
    var all = Samples()
    let lease = currentLease
    func record(_ folder: Source, _ url: URL, _ stamp: Stamp) {
      if all[stamp.key] == nil {
        all[stamp.key] = Sample(source: folder, url: url, stamp: stamp)
      }
    }
    let cancelled = { lease.isCancelled }
    for source in sources {
      guard !cancelled() else { break }
      let tree = FolderTree(root: source, otherRoots: rootKeys)
      if fullScan {
        if tree.visit(
          source, recursive: !priming && recursive.contains(source.id),
          cancelled: cancelled, file: record)
        {
          missing.remove(source.id)
        } else {
          missing.insert(source.id)
        }
        continue
      }

      // A save in one deep folder must not enumerate every file in the
      // Downloads root twice. Resolve only reported items via verified parents.
      guard let hints = changes[source.id], source.valid else { continue }
      var covered = [String]()
      var parents = [source.url.path: source]
      for path in hints.keys.sorted() {
        guard !cancelled(), !covered.contains(where: { path.hasPrefix($0) }) else { continue }
        if hints[path] == .subtree {
          guard recursive.contains(source.id), let folder = tree.directory(at: path) else {
            continue
          }
          covered.append(path + "/")
          _ = tree.visit(folder, recursive: true, cancelled: cancelled, file: record)
          continue
        }
        let directory = (path as NSString).deletingLastPathComponent
        guard directory == source.url.path || recursive.contains(source.id),
          let parent = parents[directory] ?? tree.directory(at: directory)
        else { continue }
        parents[directory] = parent
        let url = parent.url.appendingPathComponent(
          (path as NSString).lastPathComponent, isDirectory: false)
        guard url.path == path, File.acceptsName(url), let stamp = Stamp.read(url) else { continue }
        record(parent, url, stamp)
      }
    }
    if !fullScan {
      for item in settling where !cancelled() && item.source.valid {
        if let stamp = Stamp.read(item.url) { record(item.source, item.url, stamp) }
      }
      let groups = Dictionary(grouping: pool, by: { $0.source.key })
      for files in groups.values {
        guard !cancelled(), let parent = files.first?.source, parent.valid else { continue }
        for file in files where all[file.id] == nil {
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
