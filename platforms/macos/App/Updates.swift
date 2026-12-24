import AppKit
import Bridge

enum UpdateSchedule {
  static let reminder = qa_update_reminder()
  static func delay(last: Date?, now: Date = Date()) -> TimeInterval {
    qa_update_delay(last.map { now.timeIntervalSince($0) } ?? -1, 0)
  }
  static func retry(_ failures: Int) -> TimeInterval {
    qa_update_delay(-1, UInt32(clamping: max(1, failures)))
  }
}

final class Updates {
  private weak var app: App?
  private let bundle = Bundle.main
  private let installed = Bundle.main.bundleURL
  private let initialIdentity = try? UpdateInstaller.identity(Bundle.main.bundleURL)
  private let version =
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
  private let build =
    Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
  private let key = Data(
    base64Encoded: Bundle.main.object(forInfoDictionaryKey: "QAUpdatePublicKey") as? String ?? "")
  private var panel: UpdatePanel?
  private var timer: Timer?
  private var reminderTimer: Timer?
  private var pending: UpdateRelease?
  private var failures = 0
  private(set) var availableVersion: String?
  private var request: UpdateDownload?
  private var token = UUID()
  private var offer: UpdateRelease?
  private var manual = false
  private(set) var installing = false
  private static let autoKey = "automaticallyCheckUpdates"
  private static let lastKey = "lastUpdateCheck"
  private static let skippedKey = "skippedUpdateBuild"
  private static let laterKey = "remindUpdateBuild"
  private static let untilKey = "remindUpdateAfter"

  init(_ app: App) { self.app = app }
  var enabled: Bool {
    #if QA_PREVIEW
      return true
    #elseif QA_PILOT || QA_BENCH || QA_SMOKE || QA_DRAG || DEBUG
      return false
    #else
      return bundle.bundleIdentifier == UpdateRelease.identifier && key?.count == 65 && build > 0
    #endif
  }
  var automatic: Bool {
    get { defaults.object(forKey: Self.autoKey) as? Bool ?? true }
    set {
      defaults.set(newValue, forKey: Self.autoKey)
      if !newValue {
        clearPending()
        availableVersion = nil
        if !manual { cancel() }
      }
      schedule()
    }
  }

  func reset() {
    for key in [Self.autoKey, Self.lastKey, Self.skippedKey, Self.laterKey, Self.untilKey] {
      defaults.removeObject(forKey: key)
    }
    failures = 0
    clearPending()
    availableVersion = nil
    cancel()
    schedule()
  }

  func afterWake() {
    guard enabled, automatic, request == nil, panel == nil else { return }
    if pending != nil { presentWhenReady() } else { schedule() }
  }

  func schedule() {
    #if !QA_PREVIEW
      timer?.invalidate()
      timer = nil
      guard enabled, automatic else { return }
      later(UpdateSchedule.delay(last: defaults.object(forKey: Self.lastKey) as? Date))
    #endif
  }
  private func later(_ delay: TimeInterval) {
    timer?.invalidate()
    guard automatic, enabled else { return }
    timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
      self?.check(manual: false)
    }
    timer?.tolerance = min(30, delay * 0.1)
  }
  private func display() -> UpdatePanel {
    if let panel { return panel }
    let view = UpdatePanel()
    view.dismiss = { [weak self] in
      guard let self else { return }
      if let offer = self.offer, self.request == nil {
        defaults.set(offer.build, forKey: Self.laterKey)
        defaults.set(Date().addingTimeInterval(UpdateSchedule.reminder), forKey: Self.untilKey)
      }
      self.cancel()
    }
    view.skip = { [weak self] in
      guard let self, let offer = self.offer else { return }
      defaults.set(offer.build, forKey: Self.skippedKey)
      self.availableVersion = nil
      self.cancel()
    }
    view.accept = { [weak self] in self?.download() }
    panel = view
    return view
  }
  private func cancel() {
    guard !installing else { return }
    token = UUID()
    request?.cancel()
    request = nil
    panel?.window.close()
    panel = nil
    offer = nil
    manual = false
    if timer?.isValid != true { schedule() }
  }

  func check(manual: Bool) {
    guard enabled, app != nil, let key else { return }
    if manual, let panel {
      NSApp.activate(ignoringOtherApps: true)
      panel.window.makeKeyAndOrderFront(nil)
      return
    }
    if !manual {
      guard automatic else { return }
      guard panel == nil, request == nil else {
        later(300)
        return
      }
    }
    self.manual = manual
    if manual {
      clearPending()
      display().show(
        L("Checking for updates…"), L("Looking for a new QuickAttach release on GitHub."),
        cancel: L("Cancel"))
    }
    if request != nil { return }
    let id = UUID()
    token = id
    let task = UpdateDownload(limit: 16_384) { [weak self] file in
      let result = Result { try UpdateRelease.verify(Data(contentsOf: file.get()), key: key) }
      DispatchQueue.main.async {
        guard let self, self.token == id else { return }
        self.request = nil
        self.checked(result)
      }
    }
    request = task
    task.fetch(UpdateRelease.feed)
  }

  private func checked(_ result: Result<UpdateRelease, Error>) {
    do {
      let release = try result.get()
      failures = 0
      clearPending()
      availableVersion = nil
      defaults.set(Date(), forKey: Self.lastKey)
      schedule()
      guard try release.newer(than: version, build: build) else {
        if manual {
          display().show(
            L("You’re up to date"), L("QuickAttach %@ is the latest version.", version),
            symbol: "checkmark.circle", cancel: L("Done"), manual: false)
        }
        return
      }
      let advice = qa_update_offer(
        Int64(release.build), Int64(defaults.integer(forKey: Self.skippedKey)),
        Int64(defaults.integer(forKey: Self.laterKey)),
        (defaults.object(forKey: Self.untilKey) as? Date)?.timeIntervalSinceNow ?? -1,
        automatic ? 1 : 0, manual ? 1 : 0)
      if advice.badge != 0 { availableVersion = release.version }
      if advice.immediate != 0 {
        showOffer(release)
      } else if advice.when_idle != 0 {
        pending = release
        presentWhenReady()
      }
    } catch {
      if manual { failure(error) }
      if (error as? UpdateFailure) != .incompatible {
        failures += 1
        #if !QA_PREVIEW
          later(UpdateSchedule.retry(failures))
        #endif
      }
    }
  }

  private func clearPending() {
    reminderTimer?.invalidate()
    reminderTimer = nil
    pending = nil
  }

  // Fetch on schedule even during a drag. Defer only the presentation of
  // the verified offer. Waiting never triggers another network request.
  private func presentWhenReady() {
    guard automatic, let pending else { return }
    guard app?.canInterruptForUpdate == true, panel == nil, request == nil else {
      #if !QA_PREVIEW
        reminderTimer?.invalidate()
        reminderTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) {
          [weak self] _ in
          self?.presentWhenReady()
        }
      #endif
      return
    }
    clearPending()
    showOffer(pending)
  }

  private func showOffer(_ release: UpdateRelease) {
    offer = release
    let size = ByteCountFormatter.string(fromByteCount: Int64(release.size), countStyle: .file)
    display().show(
      L("QuickAttach %@ is available", release.version),
      release.highlights?.text(for: Bundle.main.preferredLocalizations.first)
        ?? L("QuickAttach will restart. macOS may ask you to grant access again."),
      versionInfo: L("Version %@ → %@ · %@", version, release.version, size),
      action: L("Update & Restart"), cancel: L("Later"), canSkip: true, manual: false)
  }

  private func download() {
    guard let offer, let key, request == nil, !installing else { return }
    guard app?.canInterruptForUpdate == true else {
      failure(nil)
      return
    }
    guard let original = try? UpdateInstaller.location(installed), original == initialIdentity
    else {
      failure(UpdateFailure.location)
      return
    }
    manual = true
    display().downloading(offer.version)
    let id = UUID()
    token = id
    let task = UpdateDownload(
      limit: offer.size,
      progress: { [weak self] bytes in
        DispatchQueue.main.async {
          guard let self, id == self.token else { return }
          self.panel?.advance(min(100, Int(bytes) * 100 / offer.size))
        }
      }
    ) { [weak self, installed] file in
      let result = Result {
        try UpdateInstaller(
          app: installed, original: original,
          release: offer, key: key, archive: file.get())
      }
      DispatchQueue.main.async {
        guard let self, id == self.token else { return }
        self.request = nil
        do { try self.install(result.get()) } catch { self.failure(error) }
      }
    }
    request = task
    task.fetch(offer.archive)
  }

  private func install(_ staged: UpdateInstaller) throws {
    guard let app, app.canInterruptForUpdate else {
      failure(nil)
      return
    }
    installing = true
    display().show(
      L("Restarting QuickAttach…"), L("The download has been verified."),
      symbol: "checkmark.shield", progress: true, manual: false)
    panel?.advance(100)
    do { try staged.swap() } catch {
      installing = false
      throw error
    }
    _ = app.hot.set(-1)
    staged.relaunch(restoreAccess: app.trusted) { [self] success in
      installing = false
      if success {
        app.quit()
      } else {
        app.register()
        failure(UpdateFailure.installation)
      }
    }
  }

  private func failure(_ error: Error?) {
    let checking = offer == nil
    offer = nil
    let reason: String
    if error == nil {
      reason = L("Finish choosing or dragging files, then try again.")
    } else {
      switch error as? UpdateFailure {
      case .unverified: reason = L("This update could not be verified. Nothing was installed.")
      case .location:
        reason = L("Move QuickAttach to a writable Applications folder, then try again.")
      case .incompatible: reason = L("This update requires a newer version of macOS.")
      case .missing where checking: reason = L("The latest release has no signed in-app update.")
      case .missing: reason = L("This download is no longer available.")
      case .connection: reason = L("Couldn’t fetch the update from GitHub. Please try again later.")
      default:
        reason = L(
          "QuickAttach could not finish updating. Check the installed app before retrying.")
      }
    }
    let link = error != nil && (error as? UpdateFailure) != .unverified
    display().show(
      L("Update unavailable"), reason, symbol: "exclamationmark.triangle",
      action: link ? L("View Releases") : nil, cancel: L("Close"), manual: false)
    if link {
      panel?.releases = { [weak self] in
        NSWorkspace.shared.open(URL(string: UpdateRelease.repo)!)
        self?.cancel()
      }
    }
  }
  #if QA_PREVIEW
    func checkInterface(language: String) {
      let current = UpdateRelease.components(version)!
      let notes = try! JSONDecoder().decode(
        UpdateRelease.Highlights.self,
        from: Data(contentsOf: URL(fileURLWithPath: "docs/releases/\(version).json")))
      precondition(notes.isValid)
      let fake = UpdateRelease(
        bundle: UpdateRelease.identifier, version: "\(current[0]).\(current[1] + 1).0",
        build: build + 1,
        minimumOS: "14.0", size: 1_540_000, sha256: Data(),
        highlights: notes)
      let now = Date()
      precondition(UpdateSchedule.delay(last: nil, now: now) == 45)
      precondition(UpdateSchedule.delay(last: now, now: now) == 3600)
      precondition(UpdateSchedule.delay(last: now.addingTimeInterval(-1800), now: now) == 1800)
      precondition(UpdateSchedule.delay(last: now.addingTimeInterval(-3700), now: now) == 45)
      precondition(UpdateSchedule.delay(last: now.addingTimeInterval(600), now: now) == 45)
      precondition((1...5).map(UpdateSchedule.retry) == [600, 1200, 2400, 3600, 3600])
      app!.dragging = true
      checked(.success(fake))
      precondition(pending?.build == fake.build && panel == nil && availableVersion == fake.version)
      app!.dragging = false
      presentWhenReady()
      precondition(pending == nil && panel != nil)
      let view = panel!.window.contentView!
      let expected = language == "zh-Hans" ? notes.zhHans : notes.en
      precondition(view.subviews.contains { ($0 as? NSTextField)?.stringValue == expected })
      capture(view, "update")
      panel?.dismiss?()
      checked(.success(fake))
      precondition(panel == nil && availableVersion == fake.version)
      let newer = UpdateRelease(
        bundle: fake.bundle, version: "\(current[0]).\(current[1] + 1).1",
        build: fake.build + 1, minimumOS: fake.minimumOS, size: fake.size, sha256: Data())
      checked(.success(newer))
      precondition(offer?.build == newer.build)
      panel?.dismiss?()
      defaults.set(Date.distantPast, forKey: Self.untilKey)
      checked(.success(newer))
      precondition(offer?.build == newer.build)
      panel?.skip?()
      precondition(panel == nil && availableVersion == nil)
      checked(.success(newer))
      precondition(panel == nil)
      manual = true
      checked(.success(newer))
      panel!.downloading(newer.version)
      panel!.advance(62)
      capture(panel!.window.contentView!, "update-progress")
      reset()
      app!.dragging = true
      checked(.success(fake))
      automatic = false
      app!.dragging = false
      presentWhenReady()
      precondition(pending == nil && panel == nil && availableVersion == nil)
      reset()
      print("PASS hourly checks, deferred offer, Later, new build, skip, manual override and off")
    }
  #endif
}

extension App {
  @objc func checkForUpdates() {
    guard canLeaveSetup() else { return }
    if panel.isVisible && !dragging && panel.attachedSheet == nil {
      previous = nil
      dismiss()
    }
    updates.check(manual: true)
  }
  @objc func setAutomaticUpdates(_ sender: NSButton) {
    updates.automatic = sender.state == .on
  }
}
