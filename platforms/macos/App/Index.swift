import AppKit
import CoreServices
import Shared

struct Grant: Codable {
  var id = UUID().uuidString
  var enabled = true
  var data: Data
  var key: String
  init?(_ url: URL) {
    guard
      let data = try? url.bookmarkData(
        options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
      let source = Source(id: id, url: url)
    else { return nil }
    self.data = data
    key = source.key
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
  final class Context {
    let onHint: (Bool) -> Void
    init(_ handler: @escaping (Bool) -> Void) { onHint = handler }
  }
  init(_ url: URL, _ queue: DispatchQueue, _ notify: @escaping (Bool) -> Void) {
    let context = Context(notify)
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
      { _, info, count, _, flags, _ in
        guard let info else { return }
        let gap = UInt32(
          kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
        Unmanaged<Context>.fromOpaque(info).takeUnretainedValue().onHint(
          (0..<count).allSatisfy { flags[$0] & gap == 0 })
      }, &ctx, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.16,
      UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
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
  private var pastePending = false
  var update: (([Candidate], Set<String>, Int, String, Bool) -> Void)?
  func configure(_ grants: [Grant], epoch: Int, clear: Bool = false) {
    queue.async { [self] in
      self.ticket += 1
      self.epoch = epoch
      self.watch = []
      self.sources = []
      self.pool = []
      self.prior = [:]
      self.observed = [:]
      self.live = []
      self.missing = []
      self.sweeping = false
      self.catalog = Catalog()
      self.pastePending = false
      if clear { return }
      for g in grants where g.enabled {
        guard let s = g.resolve() else {
          self.missing.insert(g.id)
          continue
        }
        self.sources.append(s)
        let w = Watch(s.url, self.queue) { [weak self] observed in
          guard let self, self.epoch == epoch else { return }
          if observed && !self.sweeping { self.live.insert(g.id) } else { self.live.remove(g.id) }
          self.schedule()
        }
        self.watch.append(w)
      }
      self.schedule(snapshot: true)
    }
  }
  func wake() { queue.async { self.schedule(snapshot: true) } }
  func open(_ session: String) {
    queue.async {
      self.session = session
      self.publish()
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
  private func schedule(snapshot: Bool = false) {
    ticket += 1
    let token = ticket
    if snapshot {
      live = []
      sweeping = true
    }
    queue.asyncAfter(deadline: .now() + 0.08) {
      guard self.ticket == token else { return }
      let before = autoreleasepool { self.read().mapValues { $0.stamp } }
      self.queue.asyncAfter(deadline: .now() + 0.22) {
        guard self.ticket == token else { return }
        let after = autoreleasepool { self.read() }
        let stable = after.filter { before[$0.key] == $0.value.stamp }
        let now = millis()
        // Keep compact stamps for detecting an old-mtime arrival beyond the hot set.
        self.observed = self.observed.filter { stable[$0.key] != nil }
        for (id, f) in stable where self.prior[id] != f.stamp {
          self.observed[id] = self.live.contains(f.source.id) ? now : nil
        }
        self.prior = stable.mapValues { $0.stamp }
        self.pool = Dictionary(grouping: stable.values, by: { $0.source.id }).values.flatMap {
          files in
          files.sorted { a, b in
            let t = min(now, self.observed[a.id] ?? a.stamp.modified)
            let u = min(now, self.observed[b.id] ?? b.stamp.modified)
            return t == u ? a.id < b.id : t > u
          }.prefix(200)
        }
        self.publish()
        if after.count != stable.count {
          self.schedule()
        } else {
          self.live = []
          self.sweeping = false
        }
      }
    }
  }
  private func read() -> [String: File] {
    var all = [String: File]()
    for (i, s) in sources.enumerated() {
      guard let files = scan(s) else {
        missing.insert(s.id)
        live.remove(s.id)
        continue
      }
      if watch[i].stream != nil { missing.remove(s.id) } else { missing.insert(s.id) }
      for f in files where all[f.id] == nil { all[f.id] = f }
    }
    return all
  }
  private func publish() {
    let e = epoch
    let p = pastePending
    let origin = session
    pastePending = false
    let ranked = try? catalog.replace(pool, live: live, session: session)
    let errors = ranked == nil ? missing.union(["core"]) : missing
    DispatchQueue.main.async { self.update?(ranked ?? [], errors, e, origin, p) }
  }
}
