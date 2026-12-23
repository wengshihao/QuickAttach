import AppKit
import ApplicationServices

// Discard titles and non-test applications. Never request trust or capture pixels.
let trusted = AXIsProcessTrusted()
print("AX trusted=\(trusted)")
let allowed = [
  "FixtureHost", "Google Chrome", "Safari", "Safari浏览器", "Open and Save Panel Service",
  "com.apple.appkit.xpc.openAndSavePanelService", "QuickAttach", "QuickAttach Pilot",
  "QuickAttachPilot", "DragSource",
]
let windows =
  CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
  as? [[String: Any]] ?? []
for w in windows {
  guard let owner = w[kCGWindowOwnerName as String] as? String, allowed.contains(owner),
    let b = w[kCGWindowBounds as String] as? [String: Any],
    let frame = CGRect(dictionaryRepresentation: b as CFDictionary), frame.width > 150,
    frame.height > 100
  else { continue }
  print(
    owner, "level", w[kCGWindowLayer as String] ?? "?", "visible",
    w[kCGWindowIsOnscreen as String] ?? false, "bounds", frame)
}
if let front = NSWorkspace.shared.frontmostApplication {
  print("front", allowed.contains(front.localizedName ?? "") ? front.localizedName ?? "" : "other")
}
