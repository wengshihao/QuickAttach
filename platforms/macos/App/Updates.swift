import AppKit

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
  private var request: UpdateDownload?
  private var token = UUID()
  private var offer: UpdateRelease?
  private var manual = false
  private(set) var installing = false
  private static let autoKey = "automaticallyCheckUpdates"
  private static let lastKey = "lastUpdateCheck"
  private static let skippedKey = "skippedUpdateBuild"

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
      if !newValue && !manual { cancel() }
      schedule()
    }
  }

  func reset() {
    for key in [Self.autoKey, Self.lastKey, Self.skippedKey] { defaults.removeObject(forKey: key) }
    cancel()
    schedule()
  }

  func schedule() {
    #if !QA_PREVIEW
      timer?.invalidate()
      timer = nil
      guard enabled, automatic else { return }
      let last = defaults.object(forKey: Self.lastKey) as? Date ?? .distantPast
      let delay = max(45, min(86400, 86400 + last.timeIntervalSinceNow))
      later(delay)
    #endif
  }
  private func later(_ delay: TimeInterval) {
    timer?.invalidate()
    guard automatic, enabled else { return }
    timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
      self?.check(manual: false)
    }
    timer?.tolerance = min(900, delay * 0.1)
  }
  private func display() -> UpdatePanel {
    if let panel { return panel }
    let view = UpdatePanel()
    view.dismiss = { [weak self] in self?.cancel() }
    view.skip = { [weak self] in
      guard let self, let offer = self.offer else { return }
      defaults.set(offer.build, forKey: Self.skippedKey)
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
  }

  func check(manual: Bool) {
    guard enabled, let app, let key else { return }
    if manual, let panel {
      NSApp.activate(ignoringOtherApps: true)
      panel.window.makeKeyAndOrderFront(nil)
      return
    }
    if !manual {
      guard automatic else { return }
      guard app.canInterruptForUpdate, panel == nil, request == nil else {
        later(300)
        return
      }
    }
    self.manual = manual
    if manual {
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
      if !manual {
        guard defaults.integer(forKey: Self.skippedKey) != release.build else { return }
        guard app?.canInterruptForUpdate == true else {
          later(300)
          return
        }
      }
      offer = release
      let size = ByteCountFormatter.string(fromByteCount: Int64(release.size), countStyle: .file)
      display().show(
        L("QuickAttach %@ is available", release.version),
        L("Version %@ → %@ · %@", version, release.version, size) + "\n"
          + L("QuickAttach will restart. macOS may ask you to grant access again."),
        action: L("Update & Restart"), cancel: L("Later"), canSkip: true, manual: false)
    } catch {
      if manual { failure(error) }
      if (error as? UpdateFailure) != .incompatible { later(6 * 3600) }
    }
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
    func checkInterface() {
      let current = UpdateRelease.components(version)!
      let fake = UpdateRelease(
        bundle: UpdateRelease.identifier, version: "\(current[0]).\(current[1] + 1).0",
        build: build + 1,
        minimumOS: "14.0", size: 1_540_000, sha256: Data())
      checked(.success(fake))
      let view = panel!.window.contentView!
      capture(view, "update")
      panel?.skip?()
      precondition(panel == nil)
      checked(.success(fake))
      precondition(panel == nil)
      manual = true
      checked(.success(fake))
      panel!.downloading(fake.version)
      panel!.advance(62)
      capture(panel!.window.contentView!, "update-progress")
      reset()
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
