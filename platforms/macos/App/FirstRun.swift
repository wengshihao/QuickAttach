import AppKit
import Darwin

/// Only offer presets when there is no saved configuration. In particular,
/// an empty sources array, a paused folder and an explicit false all count.
struct FirstRun {
  static let preferenceKeys =
    ["sources", "hot", "compare", "welcomed"] + PickerScope.keys

  static func needed(in preferences: UserDefaults) -> Bool {
    !preferenceKeys.contains { preferences.object(forKey: $0) != nil }
  }

  var folders: Set<SourcePreset> = [.downloads, .desktop]
  var nested = Grant.defaultSubfolders
  var scope = PickerScope.allApps

  struct Result {
    var grants = [Grant]()
    var connected = [SourcePreset]()
    var unavailable = [SourcePreset]()
    var scope: PickerScope

    func save(in preferences: UserDefaults) throws {
      let sources = try JSONEncoder().encode(grants)
      preferences.set(sources, forKey: "sources")
      scope.save(in: preferences)
    }
  }

  // Called only on Get Started, serially off the main thread. macOS may
  // ask separately for each folder. A bookmark alone doesn't prove that we
  // can list it. Never persist an inaccessible or redirected root.
  func prepare(folder: (SourcePreset) -> URL?) -> Result {
    var result = Result(scope: scope)
    for preset in SourcePreset.allCases where folders.contains(preset) {
      guard let url = folder(preset), let grant = readableGrant(url),
        !result.grants.contains(where: { $0.key == grant.key })
      else {
        result.unavailable.append(preset)
        continue
      }
      result.grants.append(grant)
      result.connected.append(preset)
    }
    return result
  }

  private func readableGrant(_ url: URL) -> Grant? {
    guard url.isFileURL, url.path != "/" else { return nil }
    let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    guard let dir = fdopendir(fd) else {
      Darwin.close(fd)
      return nil
    }
    defer { closedir(dir) }
    // A provider may allow opening a directory but deny enumeration.
    errno = 0
    guard readdir(dir) != nil || errno == 0 else { return nil }
    var opened = stat()
    var current = stat()
    guard fstat(fd, &opened) == 0, let grant = Grant(url, includesSubfolders: nested),
      grant.resolve() != nil, lstat(url.path, &current) == 0,
      opened.st_dev == current.st_dev, opened.st_ino == current.st_ino
    else { return nil }
    return grant
  }
}

/// A normal-level window so neither system prompts nor browser dialogs
/// are covered. Once configured it can stay in the background during upload.
final class FirstRunPanel: NSObject {
  private weak var owner: App?
  private let folder: (SourcePreset) -> URL?
  let window = Palette(
    contentRect: NSRect(x: 0, y: 0, width: 448, height: 376),
    styleMask: [.borderless], backing: .buffered, defer: true)
  private let body = Glass()
  private(set) var choices = FirstRun()
  private(set) var result: FirstRun.Result?
  private var working = false
  private var toggles = [NSButton]()
  private lazy var scopeMenu = choices.scope.menu(
    target: self, action: #selector(changed), individualBrowsers: false)
  private let scopeHint = label("", 12.5, .regular, .secondaryLabelColor)
  private let privacyHint = label("", 12.5, .regular, .secondaryLabelColor)
  private var primary = NSButton(), secondary = NSButton()
  private let status = label("", 12, .regular, .secondaryLabelColor)

  init(_ app: App, folder: @escaping (SourcePreset) -> URL? = { $0.folder }) {
    self.folder = folder
    super.init()
    owner = app
    window.title = "QuickAttach"
    window.contentView = body
    window.isReleasedWhenClosed = false
    window.colorSpace = .sRGB
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.hidesOnDeactivate = false
    window.keyHandler = { [weak self] event in
      guard let self else { return false }
      let cmd = event.modifierFlags.contains(.command)
      if cmd && event.charactersIgnoringModifiers == "q" {
        self.owner?.quit()
        return true
      }
      if event.keyCode == 53 || (cmd && event.charactersIgnoringModifiers == "w") {
        if !self.working { self.close() }
        return true
      }
      return false
    }
    body.wantsLayer = true
    body.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    body.layer?.cornerRadius = 20
    body.layer?.masksToBounds = true
    window.center()
    drawChoices()
  }

  func present() {
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  private func line(_ text: String, _ y: CGFloat, x: CGFloat = 26, title: Bool = false) {
    let field = label(
      text, title ? 15 : 12.5, title ? .semibold : .regular,
      title ? .labelColor : .secondaryLabelColor)
    field.centerLine(x: x - 2, y: y, width: 450 - x - 26)
    body.addSubview(field)
  }

  private func heading(_ text: String, _ symbol: String, _ y: CGFloat, color: NSColor = .systemTeal)
  {
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    icon.symbolConfiguration = .init(pointSize: 16, weight: .medium)
    icon.contentTintColor = color
    body.place(icon, 24, y - 12, 24, 24)
    line(text, y, x: 58, title: true)
  }

  private func separator(_ y: CGFloat) {
    let rule = NSBox()
    rule.boxType = .separator
    body.place(rule, 26, y, 396, 1)
  }

  private func actions(_ left: String, _ leftAction: Selector, _ right: String, _ action: Selector)
  {
    secondary = NSButton(title: left, target: self, action: leftAction)
    primary = NSButton(title: right, target: self, action: action)
    for b in [secondary, primary] {
      b.bezelStyle = .rounded
      b.controlSize = .large
      b.sizeToFit()
    }
    primary.keyEquivalent = "\r"
    primary.bezelColor = .controlAccentColor
    let w = max(128, primary.frame.width + 12)
    body.place(secondary, 26, 317, max(106, secondary.frame.width + 10), 40)
    body.place(primary, 422 - w, 317, w, 40)
  }

  private func toggle(_ title: String, _ x: CGFloat, _ y: CGFloat, _ enabled: Bool) {
    let check = NSButton(checkboxWithTitle: title, target: self, action: #selector(changed))
    check.state = enabled ? .on : .off
    check.sizeToFit()
    body.place(check, x, y - 12, check.frame.width + 4, 24)
    toggles.append(check)
  }

  private func drawChoices() {
    heading("QuickAttach", "paperclip", 32)
    line(L("Pick a file in one click or drag it into a chat."), 59)
    separator(82)
    heading(L("Folders"), "folder", 109)
    for (i, preset) in SourcePreset.allCases.enumerated() {
      toggle(preset.title, 58 + CGFloat(i) * 119, 139, choices.folders.contains(preset))
    }
    toggle(L("Subfolders"), 58, 167, choices.nested)
    heading(L("Automatic suggestions"), "rectangle.on.rectangle", 217)
    body.place(scopeMenu, 260, 203, 162, 28)
    scopeHint.centerLine(x: 56, y: 249, width: 370)
    privacyHint.centerLine(x: 56, y: 272, width: 370)
    body.addSubview(scopeHint)
    body.addSubview(privacyHint)
    updateScopeHints()
    separator(301)
    actions(L("Set Up Manually"), #selector(manual), L("Get Started"), #selector(start))
    status.centerLine(x: 24, y: 337, width: 236)
    status.isHidden = true
    body.addSubview(status)
  }

  @objc private func changed() {
    let folders = SourcePreset.allCases
    choices.folders = Set(folders.filter { toggles[$0.rawValue].state == .on })
    choices.nested = toggles[folders.count].state == .on
    toggles[folders.count].isEnabled = !choices.folders.isEmpty
    if let scope = PickerScope(selection: scopeMenu) { choices.scope = scope }
    updateScopeHints()
    primary.isEnabled = !choices.folders.isEmpty
  }

  private func updateScopeHints() {
    switch choices.scope {
    case .allApps: scopeHint.stringValue = L("Show suggestions in Finder and system file dialogs.")
    case .off: scopeHint.stringValue = L("Use Suggested Files from the menu bar or with a shortcut.")
    default: scopeHint.stringValue = L("Safari and Chrome file pickers only.")
    }
    privacyHint.stringValue = choices.scope == .off ? ""
      : L("Accessibility lets QuickAttach read and control other apps.")
  }

  @objc private func start() {
    guard !working, result == nil, !choices.folders.isEmpty else { return }
    working = true
    scopeMenu.isEnabled = false
    for b in toggles + [primary] { b.isEnabled = false }
    secondary.isHidden = true
    status.stringValue = L("Checking folder access…")
    status.isHidden = false
    // Do not activate the window again after a prompt. macOS may be
    // showing System Settings as the next step.
    DispatchQueue.global(qos: .userInitiated).async { [weak self, choices, folder] in
      let prepared = choices.prepare(folder: folder)
      DispatchQueue.main.async { [weak self] in
        guard let self, let owner = self.owner, owner.firstRun === self else { return }
        self.working = false
        owner.applyFirstRun(prepared)
        self.refresh(prepared)
        if !prepared.grants.isEmpty && owner.assistEnabled && !owner.trusted {
          owner.openAccessSettings()
        }
      }
    }
  }

  func refresh(_ prepared: FirstRun.Result? = nil) {
    if let prepared { result = prepared }
    guard let result, let owner else { return }
    body.reset()
    toggles.removeAll()
    let accessible = !result.grants.isEmpty
    let pending = accessible && result.scope != .off && !owner.trusted
    heading("QuickAttach", "paperclip", 32)
    line(
      owner.conflict
        ? L("Click the paper clip in the menu bar.")
        : L("Press ⌥⇧A or click the paper clip in the menu bar."), 59)
    separator(82)
    let skipped = result.unavailable.map(\.title).joined(separator: " · ")
    let connected = result.connected.map(\.title).joined(separator: " · ")
    if skipped.isEmpty {
      heading(L("Folders connected"), "checkmark.circle.fill", 111, color: .systemGreen)
      line(connected, 141, x: 58)
    } else if accessible {
      heading(L("%@ is ready", connected), "checkmark.circle.fill", 111, color: .systemGreen)
      line(L("No access to %@.", skipped), 141, x: 58)
    } else {
      heading(L("No access to %@.", skipped), "exclamationmark.triangle", 111, color: .systemOrange)
      line(L("You can add these folders later in Settings."), 141, x: 58)
    }
    if pending {
      heading(L("Allow automatic suggestions"), "rectangle.on.rectangle", 191)
      line(L("In System Settings → Privacy & Security, turn on"), 223, x: 58)
      if #available(macOS 27, *) {
        line(L("QuickAttach in Device Control and Data Access."), 245, x: 58)
      } else {
        line(L("QuickAttach in Accessibility."), 245, x: 58)
      }
      line(L("If it’s missing, drag QuickAttach into the list."), 276, x: 58)
      actions(
        L("Suggested Files"), #selector(files), L("Open System Settings…"), #selector(openPrivacy))
    } else {
      let enabled = accessible && result.scope != .off
      if enabled {
        heading(L("Automatic suggestions are on."), "checkmark.circle.fill", 191, color: .systemGreen)
        line(L("Pick a suggestion, then confirm in the file picker."), 223, x: 58)
      } else {
        heading(L("Suggested Files"), "paperclip", 191)
        line(
          accessible
            ? L("Drag a file into a chat or website.") : L("Choose a folder for suggestions."), 223,
          x: 58)
      }
      if enabled {
        actions(L("Settings…"), #selector(settings), L("Done"), #selector(close))
      } else if accessible {
        actions(L("Settings…"), #selector(settings), L("Suggested Files"), #selector(files))
      } else {
        actions(L("Done"), #selector(close), L("Manage Folders…"), #selector(settings))
      }
    }
    separator(301)
    let close = glyph(L("Close Esc"), "xmark", self, #selector(close))
    body.place(close, 393, 17, 32, 30)
    window.invalidateShadow()
  }

  @objc private func openPrivacy() { owner?.openAccessSettings() }
  @objc private func files() { owner?.show() }
  @objc private func settings() { owner?.preferences() }
  @objc private func manual() {
    close()
    owner?.preferences()
  }
  @objc func close() {
    guard !working, let owner else { return }
    if result == nil {
      owner.applyFirstRun(FirstRun.Result(scope: .off))
    }
    window.close()
    owner.firstRun = nil
  }
}
