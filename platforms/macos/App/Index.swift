import Bridge
import Foundation
import Shared

/// Serial executor for the Rust library. Owns native capabilities, never scan policy.
final class Index {
  let queue = DispatchQueue(
    label: "app.quickattach.files", qos: .userInitiated, autoreleaseFrequency: .workItem)
  private var sources = [Source](), watch = [Watch](), catalog = Catalog()
  private var missing = Set<String>(), pool = [File]()
  private var epoch = 0, session = UUID().uuidString
  private var observed = [String: Int64]()
  private var activeGrants = [Grant]()
  private var audit: DispatchWorkItem?
  private var visible = false
  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
  private var state: QACommand { qa_drive(catalog.service, UInt8(QA_STATE), uptime) }
  private var recursive = Set<String>(), rootKeys = Set<String>()
  private var changes = [String: [String: Watch.Scope]]()
  private var settling = [Sample]()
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
      self.currentLease = lease
      self.recursive = Set(grants.filter { $0.enabled && $0.includesSubfolders }.map(\.id))
      self.rootKeys = Set(grants.map(\.key))
      self.changes = [:]
      self.settling = []
      self.epoch = epoch
      self.watch = []
      self.sources = []
      self.pool = []
      self.observed = [:]
      self.audit?.cancel()
      self.audit = nil
      self.activeGrants = clear ? [] : grants.filter(\.enabled)
      self.missing = []
      self.catalog = Catalog()
      self.pastePending = false
      if clear { return }
      self.connect()
      self.drive(self.recursive.isEmpty ? QA_RESET : QA_PRIME)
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
          self.drive(QA_RESET)
          return
        }
        for (raw, scope) in hint.changes {
          let path =
            raw.hasPrefix(physicalPrefix) ? prefix + raw.dropFirst(physicalPrefix.count) : raw
          guard path.hasPrefix(prefix), (self.changes[g.id]?.count ?? 0) < 512 else {
            self.drive(QA_RESET)
            return
          }
          if !g.includesSubfolders && (path as NSString).deletingLastPathComponent != s.url.path {
            continue
          }
          if self.changes[g.id]?[path] != .subtree {
            self.changes[g.id, default: [:]][path] = scope
          }
        }
        if self.changes[g.id] != nil { self.drive(QA_EVENT) }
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
    guard !activeGrants.isEmpty, !currentLease.isCancelled else { return }
    let needed = visible || !missing.isEmpty || watch.contains { $0.stream == nil }
    let delay = qa_audit_delay(catalog.service, uptime, needed ? 1 : 0)
    guard delay >= 0 else { return }
    let job = DispatchWorkItem { [weak self] in self?.drive(QA_AUDIT) }
    audit = job
    queue.asyncAfter(deadline: .now() + delay, execute: job)
  }
  func setVisible(_ value: Bool) {
    queue.async {
      guard self.visible != value else { return }
      self.visible = value
      self.planAudit()
    }
  }
  func wake() { queue.async { self.drive(QA_RESET) } }
  func reconcile(full: Bool = false) {
    queue.async { self.drive(full ? QA_AUDIT : QA_RECONCILE) }
  }

  func open(_ session: String) {
    queue.async {
      self.session = session
      if self.state.open_ready != 0 { self.publish() }
      self.drive(QA_RECONCILE)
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
  private struct Sample {
    let source: Source
    let name: String
    let stamp: Stamp
    // Only a cached local row with no matching event can take this path.
    // Its origin is deliberately excluded from the stability comparison.
    var carried = false
    func matches(_ other: Sample) -> Bool {
      stamp == other.stamp && name == other.name && source == other.source
    }
    var url: URL { source.url.appendingPathComponent(name, isDirectory: false) }
  }
  // Rust pairs both passes by identity. The adapter retains only the native
  // rows needed to compare directory identity, spelling and file stamps.
  private typealias Samples = [Sample]

  private func drive(_ event: Int) {
    guard !activeGrants.isEmpty, !currentLease.isCancelled else { return }
    if event == QA_RESET || event == QA_PRIME {
      changes = [:]
      settling = []
    }
    run(qa_drive(catalog.service, UInt8(event), uptime))
  }

  private func run(_ step: QACommand, before: Samples? = nil) {
    let lease = currentLease
    switch Int(step.effect) {
    case QA_READ:
      queue.async { [self] in
        guard currentLease === lease, !lease.isCancelled, state.ticket == step.ticket else {
          return
        }
        if step.full != 0 {
          audit?.cancel()
          if step.shallow == 0 { connect() }
        }
        let rows = autoreleasepool { read(first: true) }
        guard !lease.isCancelled else { return }
        run(
          qa_drive(catalog.service, UInt8(rows.isEmpty ? QA_EMPTY : QA_SAMPLED), uptime),
          before: rows)
      }
    case QA_VERIFY:
      guard let before else { return }
      queue.asyncAfter(deadline: .now() + step.delay) { [self] in
        guard currentLease === lease, !lease.isCancelled, state.ticket == step.ticket else {
          return
        }
        let after = autoreleasepool { read() }
        guard !lease.isCancelled else { return }
        let next = autoreleasepool { settle(before, after) }
        guard !lease.isCancelled else { return }
        if Int(next.effect) == QA_FAILED {
          catalog = Catalog()
          pool = []
          settling = []
          observed = [:]
          changes = [:]
          publish(failed: true)
          planAudit()
          return
        }
        if next.publish != 0 { publish() }
        if Int(next.effect) != QA_VERIFY {
          if step.shallow == 0 { changes = [:] }
          settling = []
        }
        run(next, before: after)
      }
    case QA_SCHEDULE: planAudit()
    default: break
    }
  }

  /// Review only rows requested by the engine. Never reuse cloud metadata
  /// or transfer a click across identity, directory or file version changes.
  private final class Review {
    let old: [File], before: Samples, items: Samples, full: Bool
    let changes: [String: [String: Watch.Scope]], subtrees: [String: [String]]
    let ordinals: [String: UInt32]
    var files = [File](), times = [String: Int64](), retry = [Sample]()
    init(_ owner: Index, _ before: Samples, _ items: Samples) {
      old = owner.pool
      self.before = before
      self.items = items
      full = owner.state.full != 0
      changes = owner.changes
      subtrees = owner.changes.mapValues {
        $0.compactMap { $0.value == .subtree ? $0.key + "/" : nil }
      }
      ordinals = Dictionary(
        uniqueKeysWithValues: owner.sources.enumerated().map { ($1.id, UInt32($0)) })
    }
    func inspect(_ index: Int, before prior: Int) -> QASample {
      let item = items[index]
      let id = item.source.id
      let notified: Bool
      if !item.carried, let hints = changes[id] {
        let path = item.source.url.path + "/" + item.name
        notified = hints[path] != nil || subtrees[id]?.contains { path.hasPrefix($0) } == true
      } else {
        notified = false
      }
      return item.stamp.sample(
        source: ordinals[id] ?? UInt32.max,
        stable: before.indices.contains(prior) && before[prior].matches(item), notified: notified)
    }
    func accept(_ plan: QASelection, previous: Int) -> UInt8 {
      let row = items[plan.index]
      if plan.retry != 0 {
        retry.append(row)
        return 0
      }
      let file: File
      if old.indices.contains(previous),
        !old[previous].isCloudItem, old[previous].stamp == row.stamp,
        old[previous].source == row.source, old[previous].name == row.name,
        !full || Stamp.read(old[previous].url) == row.stamp
      {
        file = old[previous]
      } else {
        guard let fresh = File(source: row.source, url: row.url), fresh.stamp == row.stamp else {
          return 0
        }
        file = fresh
      }
      if plan.observed != 0 { times[file.id] = plan.observed_at }
      files.append(file)
      return 1
    }
  }

  private func settle(_ before: Samples, _ after: Samples) -> QACommand {
    let review = Review(self, before, after)
    let context = Unmanaged.passUnretained(review).toOpaque()
    let step = before.map { $0.stamp.opaqueID }.withUnsafeBufferPointer { first in
      after.map { $0.stamp.opaqueID }.withUnsafeBufferPointer { second in
        qa_settle(
          catalog.service, first.baseAddress, first.count, second.baseAddress, second.count,
          sources.count, millis(), { ProcessInfo.processInfo.systemUptime }, context,
          { ptr, index, prior, out in
            out!.pointee = Unmanaged<Review>.fromOpaque(ptr!).takeUnretainedValue().inspect(
              index, before: prior)
          },
          { ptr, row, previous in
            Unmanaged<Review>.fromOpaque(ptr!).takeUnretainedValue().accept(row, previous: previous)
          })
      }
    }
    pool = review.files
    observed = review.times
    settling = review.retry
    return step
  }

  private func read(first: Bool = false) -> Samples {
    let scope = state
    let fullScan = scope.full != 0
    let priming = scope.shallow != 0
    let eventOnly = scope.incremental != 0
    var all = Samples()
    all.reserveCapacity(fullScan ? scope.reserve : pool.count)
    let lease = currentLease
    func record(_ folder: Source, _ name: String, _ stamp: Stamp) {
      all.append(Sample(source: folder, name: name, stamp: stamp))
    }
    let cancelled = { lease.isCancelled }
    for source in sources {
      guard !cancelled() else { break }
      let tree = FolderTree(root: source, otherRoots: rootKeys)
      if fullScan {
        if tree.visitNames(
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
          _ = tree.visitNames(folder, recursive: true, cancelled: cancelled, file: record)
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
        record(parent, url.lastPathComponent, stamp)
      }
    }
    if !fullScan {
      for item in settling where !cancelled() && item.source.valid {
        if let stamp = Stamp.read(item.url) { record(item.source, item.name, stamp) }
      }
      let groups = Dictionary(grouping: pool, by: { $0.source.key })
      var pass = Source.ValidationPass()
      for files in groups.values {
        guard !cancelled(), let parent = files.first?.source else { continue }
        // A normal file event invalidates its paths, not every sibling. Keep
        // checking ancestors, cloud items, structural events and unstable files.
        // For removals/replacements the old ID at a touched path must not survive.
        let hints = changes[parent.id]
        let carry = eventOnly && hints?.values.contains(.subtree) != true
        // An unchanged row does not read through the parent on pass one.
        // Verify its ancestor chain before carrying it into the result.
        if carry && !files.contains(where: { $0.isCloudItem }) {
          if !first && !pass.accepts(parent) { continue }
        } else if !parent.valid {
          continue
        }
        for file in files {
          if carry && !file.isCloudItem && hints?[file.path] == nil {
            all.append(Sample(source: parent, name: file.name, stamp: file.stamp, carried: true))
          } else if !carry || file.isCloudItem, let stamp = Stamp.read(file.url) {
            record(parent, file.name, stamp)
          }
        }
      }
    }
    return all
  }
  private func publish(failed: Bool = false) {
    let e = epoch
    let p = pastePending
    let origin = session
    pastePending = false
    let ranked = failed ? nil : try? catalog.replace(pool, observed: observed, session: session)
    let errors = ranked == nil ? missing.union(["core"]) : missing
    DispatchQueue.main.async { self.update?(ranked ?? [], errors, e, origin, p) }
  }
}
