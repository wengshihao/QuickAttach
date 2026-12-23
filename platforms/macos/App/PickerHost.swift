import Foundation

/// Browser-specific gates, independent of the local user's access grant.
/// Chrome's <input type=file> and File > Open expose the same native sheet.
enum PickerHost: Int, CaseIterable {
  case safari, chrome

  init?(bundle: String?, app: String?) {
    switch (bundle, app) {
    case ("com.apple.Safari", "Safari.app"): self = .safari
    case ("com.google.Chrome", "Google Chrome.app"): self = .chrome
    default: return nil
    }
  }

  var preference: String { self == .safari ? "safariAssist" : "chromeAssist" }
  var label: String { self == .safari ? "Safari" : "Chrome" }
  var heading: String {
    self == .safari ? L("Safari · Choose a file") : L("Chrome · Choose a file")
  }
  var option: String { self == .safari ? L("Safari uploads") : L("Chrome files") }
  var caption: String {
    self == .safari
      ? L("Pick a file here. Confirm in Safari.") : L("Pick a file here. Confirm in Chrome.")
  }

  func accepts(title: String?, prompt: Bool) -> Bool {
    switch self {
    case .safari: return prompt && ["上传", "上傳", "Upload"].contains(title ?? "")
    case .chrome: return ["打开", "打開", "開啟", "Open"].contains(title ?? "")
    }
  }

  /// Folder pickers can confirm the current directory without a file.
  /// An initial selection can also be a previous choice. Never assume it is a file.
  static func canAttach(
    confirmEnabled: Bool?, alreadyAttached: Bool, hasSingleSelection: Bool = false
  ) -> Bool {
    guard let confirmEnabled else { return false }
    return !confirmEnabled || (alreadyAttached && hasSingleSelection)
  }
}

/// Timing is relative to the first geometry read of this exact upload sheet.
/// A focus transition often precedes the remote panel becoming queryable.
enum PickerTiming {
  static let fallback: TimeInterval = 0.38
  static let retries: [TimeInterval] = [0.045, 0.09, 0.16]

  // A focused list can still belong to a directory picker whose confirmation
  // button is about to become enabled. Never shorten this for list focus.
  static func deadline(_ host: PickerHost, observedAt: TimeInterval) -> TimeInterval {
    observedAt + (host == .safari ? 0.320 : 0)
  }
}
