import AppKit
import Bridge

/// Apply the product scope before observing any app. Opening an existing
/// installation must never expand the set of apps that it observes.
enum PickerScope: String {
  case allApps, browsers, safariOnly, chromeOnly, off
  static let key = "suggestionScope"
  static let keys = [key, "safariAssist", "chromeAssist"]

  static func load(_ preferences: UserDefaults) -> Self {
    if let stored = preferences.string(forKey: key) {
      return Self(rawValue: stored) ?? .off
    }
    switch (preferences.bool(forKey: "safariAssist"), preferences.bool(forKey: "chromeAssist")) {
    case (true, true): return .browsers
    case (true, false): return .safariOnly
    case (false, true): return .chromeOnly
    case (false, false): return .off
    }
  }

  func save(in preferences: UserDefaults) {
    preferences.set(rawValue, forKey: Self.key)
    // Preserve a useful, browser-only configuration if the user rolls back.
    preferences.set(includes(.safari), forKey: "safariAssist")
    preferences.set(includes(.chrome), forKey: "chromeAssist")
  }

  func includes(_ host: PickerHost) -> Bool {
    switch self {
    case .allApps: return true
    case .browsers: return host == .safari || host == .chrome
    case .safariOnly: return host == .safari
    case .chromeOnly: return host == .chrome
    case .off: return false
    }
  }

  var title: String {
    switch self {
    case .allApps: return L("All Apps")
    case .browsers: return L("Browsers Only")
    case .safariOnly: return L("Safari Only")
    case .chromeOnly: return L("Chrome Only")
    case .off: return L("Off")
    }
  }

  func menu(target: AnyObject, action: Selector, individualBrowsers: Bool) -> NSPopUpButton {
    let menu = NSPopUpButton(frame: .zero, pullsDown: false)
    let choices: [Self] =
      individualBrowsers
      ? [.allApps, .browsers, .safariOnly, .chromeOnly, .off]
      : [.allApps, .browsers, .off]
    for choice in choices {
      if choice == .off { menu.menu?.addItem(.separator()) }
      menu.addItem(withTitle: choice.title)
      menu.lastItem?.representedObject = choice.rawValue
    }
    menu.selectItem(withTitle: title)
    menu.target = target
    menu.action = action
    menu.setAccessibilityLabel(L("Automatic suggestions"))
    return menu
  }

  init?(selection: NSPopUpButton) {
    guard let value = selection.selectedItem?.representedObject as? String else { return nil }
    self.init(rawValue: value)
  }
}

/// A browser-specific match is required only in a restricted scope.
/// Chrome's <input type=file> and File > Open expose the same native sheet.
enum PickerHost: Int, CaseIterable {
  case safari, chrome, application, save, finder

  init?(bundle: String?, app: String?, executable: String? = nil) {
    // Finder can rename an app bundle without changing the browser executable.
    // Keep the exact browser ID and reject helper and web-app processes.
    switch bundle {
    case "com.apple.finder" where executable == "Finder" || app == "Finder.app": self = .finder
    case "com.apple.Safari" where app == "Safari.app" || executable == "Safari": self = .safari
    case "com.google.Chrome" where app == "Google Chrome.app" || executable == "Google Chrome":
      self = .chrome
    default: return nil
    }
  }

  var label: String {
    switch self {
    case .safari: return "Safari"
    case .chrome: return "Chrome"
    case .finder: return L("Finder")
    case .application, .save: return L("File picker")
    }
  }

  // Default scope depends on the surface, never on the host's language,
  // its button title, the selected files or how the user opened the window.
  static func surface(identifier: String, role: String, in host: PickerHost) -> Self? {
    guard ["AXSheet", "AXWindow", "AXDialog"].contains(role) else { return nil }
    switch identifier {
    case "open-panel": return .application
    case "save-panel": return .save
    case "FinderWindow" where host == .finder && role == "AXWindow": return .finder
    default: return nil
    }
  }

  var restrictedBrowser: Bool { self == .safari || self == .chrome }

  // NSOpenPanel.canChooseFiles and .canChooseDirectories are independent.
  // An enabled default button with an empty selection says nothing about
  // whether the user can also pick a file. Only Save must skip file selection.
  var selectsFiles: Bool { self == .application || restrictedBrowser }

  // The native panel can use a different language from the browser or QuickAttach.
  // Match whole labels only. "Open Folder" and "Save" must never qualify.
  private static let openTitles: Set<String> = [
    "Open", "打开", "打開", "開啟", "開く", "열기", "Öffnen", "Ouvrir", "Abrir", "Apri",
    "Buka", "Avaa", "Aç", "Megnyitás", "Открыть", "Άνοιγμα", "Obre", "Öppna", "Åbn",
    "Otwórz", "Åpne", "Otvoriť", "Otevřít", "Odpri", "Mở", "Deschideți", "Відкрити",
    "Otvori", "פתיחה", "فتح", "खोलें", "เปิด",
  ]
  private static func labelText(_ text: String?) -> String {
    (text ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
      .trimmingCharacters(in: CharacterSet(charactersIn: "\u{200e}\u{200f}\u{2026}:： "))
  }
  static func uploadPrompt(_ text: String?) -> Bool {
    [
      "选取文件以上传", "选择文件以上传", "選擇檔案來上傳", "選取檔案來上傳", "選取檔案以上傳",
      "Choose File to Upload", "Choose Files to Upload",
    ].contains(labelText(text))
  }
  func accepts(title: String?, prompt: Bool) -> Bool {
    let label = Self.labelText(title)
    switch self {
    case .safari: return prompt && ["上传", "上傳", "Upload"].contains(label)
    case .chrome: return Self.openTitles.contains(label)
    case .application, .save, .finder: return false
    }
  }

  /// Folder pickers can confirm the current directory without a file.
  /// A restored selection can establish a file picker only if it is an
  /// independently verified file. A row alone could be a folder.
  static func canAttach(
    confirmEnabled: Bool?, alreadyAttached: Bool, hasSelection: Bool = false,
    verifiedFile: Bool = false
  ) -> Bool {
    guard let confirmEnabled else { return false }
    return !confirmEnabled || (hasSelection && (alreadyAttached || verifiedFile))
  }
}

/// Timing is relative to the first geometry read of this exact open panel.
/// A focus transition often precedes the remote panel becoming queryable.
enum PickerTiming {
  private static let timing = qa_picker_timing()
  static let fallback = timing.fallback
  static let retries: [TimeInterval] = [timing.first, timing.second, timing.third]

  // A focused list can still belong to a directory picker whose confirmation
  // button is about to become enabled. Never shorten this for list focus.
  static func deadline(_ host: PickerHost, observedAt: TimeInterval) -> TimeInterval {
    observedAt + (host == .safari ? timing.settle : 0)
  }
}
