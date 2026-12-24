import AppKit
import ApplicationServices
import Shared

// Allowlisted native file sheets. Never invoke the host's default button, paste
// from the clipboard or inspect the web document.
enum AX {
  typealias Element = AXUIElement
  static func value(_ e: Element, _ attr: String) -> CFTypeRef? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
    return v
  }
  static func text(_ e: Element, _ attr: String) -> String? {
    let raw = value(e, attr)
    return (raw as? String) ?? (raw as? NSAttributedString)?.string
  }
  static func one(_ e: Element, _ attr: String) -> Element? {
    guard let v = value(e, attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
  }
  static func many(_ e: Element, _ attr: String = "AXChildren", _ count: Int = 48, start: Int = 0)
    -> [Element]
  {
    var list: CFArray?
    guard AXUIElementCopyAttributeValues(e, attr as CFString, start, count, &list) == .success
    else {
      return []
    }
    return list as? [Element] ?? []
  }
  static func actions(_ e: Element) -> [String] {
    var result: CFArray?
    guard AXUIElementCopyActionNames(e, &result) == .success else { return [] }
    return result as? [String] ?? []
  }
  static func role(_ e: Element) -> String { text(e, "AXRole") ?? "" }
  static func id(_ e: Element) -> String { text(e, "AXIdentifier") ?? "" }
  static func rect(_ e: Element) -> CGRect? {
    guard let p = value(e, "AXPosition"), let s = value(e, "AXSize"),
      CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
    else { return nil }
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
      AXValueGetValue(s as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: origin, size: size)
  }
  static func canSet(_ e: Element, _ key: String) -> Bool {
    var flag: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(e, key as CFString, &flag) == .success && flag.boolValue
  }
  static func enabled(_ e: Element) -> Bool { (value(e, "AXEnabled") as? Bool) == true }
  static func url(_ element: Element) -> URL? {
    if let u = value(element, "AXURL") as? URL, u.isFileURL { return u }
    return nil
  }
  static func rowURL(_ row: Element) -> URL? {
    if let u = url(row) { return u }
    for cell in many(row, "AXChildren", 3) {
      if let u = url(cell) { return u }
      for child in many(cell, "AXChildren", 5) {
        if let u = url(child) { return u }
      }
    }
    return nil
  }
  // Do not walk rows, the sidebar or a browser web area to detect an upload sheet.
  static func scan(_ sheet: Element) -> [(element: Element, role: String)] {
    var queue = [sheet]
    var out = [(element: Element, role: String)]()
    var i = 0
    while i < queue.count && i < 70 {
      let node = queue[i]
      i += 1
      for child in many(node) {
        let kind = role(child)
        switch kind {
        case "AXGroup", "AXSplitGroup", "AXScrollArea", "AXUnknown":
          if queue.count < 70 { queue.append(child) }
        case "AXButton", "AXPopUpButton", "AXOutline", "AXTable", "AXList", "AXGrid", "AXBrowser",
          "AXStaticText":
          out.append((child, kind))
        default: break
        }
      }
    }
    return out
  }
}

struct UploadTarget {
  let host: PickerHost
  let observedAt: TimeInterval
  let pid: pid_t, sheet: AXUIElement, ok: AXUIElement, pane: PickerPane?, bounds: CGRect
  var actionButtons: [CGRect] = []
  func eligible(attached: Bool) -> Bool {
    let enabled = AX.value(ok, "AXEnabled") as? Bool
    return PickerHost.canAttach(
      confirmEnabled: enabled, alreadyAttached: attached,
      hasSingleSelection: attached && enabled == true && pane?.selection?.count == 1)
  }
  func same(_ other: UploadTarget) -> Bool {
    host == other.host && pid == other.pid && CFEqual(sheet, other.sheet)
  }
}
enum Selection: String, CaseIterable {
  case verified = "Confirm in the dialog"
  case stale = "File changed. Reselect."
  case unsupported = "Check the selected file"
  case absent = "Check folder or file type"
  case view = "Try selecting again"
  case navigation = "Choose in the dialog"
}

// One header slot for the next step, even when the user scrolls during navigation.
enum PickerNotice: Equatable {
  case changed, checking, opening
  case folder(Int, Int)
  case goTo, confirmFolder
  case result(Selection)

  var text: String {
    switch self {
    case .changed: return L("Move away to refresh")
    case .checking: return L("Checking file…")
    case .opening: return L("Opening folder…")
    case .folder(let i, let n): return L("Folder %ld of %ld…", i, n)
    case .goTo: return L("Press ⇧⌘G")
    case .confirmFolder: return L("Confirm the folder")
    case .result(let outcome): return L(outcome.rawValue)
    }
  }

  var style: (symbol: String, tint: NSColor, row: FileFace.State) {
    switch self {
    case .changed: return ("arrow.clockwise", .controlAccentColor, .idle)
    case .goTo: return ("keyboard", .controlAccentColor, .working)
    case .confirmFolder, .opening, .folder: return ("folder", .controlAccentColor, .working)
    case .checking: return ("magnifyingglass", .controlAccentColor, .working)
    case .result(.verified): return ("checkmark.circle.fill", .systemGreen, .verified)
    case .result: return ("exclamationmark.triangle.fill", .systemOrange, .warning)
    }
  }
}
private struct Match {
  let pane: PickerPane, row: AXUIElement
  func matches(_ f: File) -> Bool {
    guard let u = AX.rowURL(row) else { return false }
    return PickerRules.matches(u, file: f)
  }
}

final class Probe {
  var app: AXUIElement?
  var pid: pid_t = 0
  var diagnostics = false
  private var last = ""
  private(set) var transitioning = false

  func report(_ status: String) {
    if diagnostics && status != last {
      last = status
      print("AX", status)
      fflush(stdout)
    }
  }
  func target(_ browser: pid_t, forDisplay: Bool = false) -> UploadTarget? {
    transitioning = false
    guard AXIsProcessTrusted(),
      let front = NSWorkspace.shared.frontmostApplication,
      front.processIdentifier == browser
    else { return nil }
    #if QA_VIEW_CHECK
      guard browser == getpid() else { return nil }
      let host = PickerHost.chrome
    #else
      guard
        let host = PickerHost(
          bundle: front.bundleIdentifier, app: front.bundleURL?.lastPathComponent)
      else { return nil }
    #endif
    if pid != browser {
      pid = browser
      app = AXUIElementCreateApplication(pid)
      if let app { AXUIElementSetMessagingTimeout(app, 0.14) }
    }
    guard let app, let win = AX.one(app, "AXFocusedWindow") else {
      transitioning = true
      report("no-focus")
      return nil
    }
    var candidates = [win]
    if let focus = AX.one(app, "AXFocusedUIElement") {
      if let top = AX.one(focus, "AXTopLevelUIElement") { candidates.append(top) }
    }
    candidates += AX.many(win, "AXSheets", 2)
    candidates += AX.many(win, "AXChildren", 24).filter { AX.role($0) == "AXSheet" }
    guard
      let sheet = candidates.first(where: {
        AX.id($0) == "open-panel" && ["AXSheet", "AXWindow", "AXDialog"].contains(AX.role($0))
      }),
      let box = AX.rect(sheet)
    else {
      report("no-open-panel")
      return nil
    }
    // Start the stability interval at this sheet's first known geometry.
    // Native AX IPC for the controls below can span most of its animation.
    let observedAt = now
    guard AX.many(sheet, "AXSheets", 1).isEmpty,
      !candidates.contains(where: { AX.id($0) == "GoToWindow" }),
      !AX.many(sheet).contains(where: { AX.id($0) == "GoToWindow" })
    else {
      report("nested-sheet")
      return nil
    }
    let controls = AX.scan(sheet)
    let ok =
      AX.one(sheet, "AXDefaultButton")
      ?? controls.first { $0.role == "AXButton" && AX.id($0.element) == "OKButton" }?.element
    let cancel =
      AX.one(sheet, "AXCancelButton")
      ?? controls.first { $0.role == "AXButton" && AX.id($0.element) == "CancelButton" }?.element
    guard let ok, let cancel, AX.role(ok) == "AXButton", AX.id(ok) == "OKButton",
      AX.id(cancel) == "CancelButton", AX.enabled(cancel)
    else {
      transitioning = true
      report("unexpected-buttons")
      return nil
    }
    let title = AX.text(ok, "AXTitle")
    let prompt =
      host == .safari
      && controls.contains { element, role in
        role == "AXStaticText"
          && ["选取文件以上传", "選擇檔案來上傳", "Choose File to Upload", "Choose Files to Upload"].contains(
            AX.text(element, "AXValue") ?? "")
      }
    guard host.accepts(title: title, prompt: prompt) else {
      report("unexpected-purpose")
      return nil
    }
    let pane = PickerPane.locate(controls)
    report(host == .safari ? "upload-sheet" : "chrome-file-sheet")
    return UploadTarget(
      host: host, observedAt: observedAt, pid: browser, sheet: sheet, ok: ok, pane: pane,
      bounds: box, actionButtons: forDisplay ? [ok, cancel].compactMap(AX.rect) : [])
  }
  private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
  private func inFront(_ pid: pid_t) -> Bool {
    AXIsProcessTrusted() && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  }

  private func hasFocus(_ element: AXUIElement, in target: UploadTarget) -> Bool {
    if let top = AX.one(element, "AXTopLevelUIElement"), CFEqual(top, target.sheet) { return true }
    var node: AXUIElement? = element
    for _ in 0..<16 {
      guard let current = node else { break }
      if CFEqual(current, target.sheet) { return true }
      // The remote panel can stop the AX parent chain at its process
      // boundary. This container was just located within this exact sheet.
      if let pane = target.pane, CFEqual(current, pane.container) { return true }
      if AX.role(current) == "AXWebArea" { return false }
      node = AX.one(current, "AXParent")
    }
    return false
  }

  // This picker is hosted remotely. Address only directory controls belonging
  // to it. A title is useful for navigation but is never proof of a file.
  private func activePicker(_ t: UploadTarget, valid: () -> Bool) -> Bool {
    guard valid(), let current = target(t.pid), current.same(t), current.pane != nil, let app
    else { return false }
    if let focus = AX.one(app, "AXFocusedUIElement") {
      guard AX.id(focus) != "PathTextField", hasFocus(focus, in: current) else {
        report("picker-focus-changed")
        return false
      }
    } else {
      // A remote file view may have no focused child before the first
      // selection. Require the exact focused panel or its parent's only
      // direct sheet. Never fall back from an explicitly conflicting focus.
      guard let window = AX.one(app, "AXFocusedWindow") else { return false }
      if !CFEqual(window, current.sheet) {
        var sheets = AX.many(window, "AXSheets", 2)
        if sheets.isEmpty { sheets = AX.many(window).filter { AX.role($0) == "AXSheet" } }
        guard sheets.count == 1, CFEqual(sheets[0], current.sheet) else { return false }
      }
    }
    return valid() && inFront(t.pid)
  }

  private func sidebar(_ route: DirectoryRoute, in t: UploadTarget, valid: () -> Bool) -> Int? {
    let labels = route.folders.indices.reduce(into: Set<String>()) {
      $0.formUnion(route.labels(at: $1))
    }
    let bars = AX.scan(t.sheet).map(\.element).filter {
      AX.role($0) == "AXOutline" && AX.id($0) != "ListView"
        && ["边栏", "側邊欄", "Sidebar", "sidebar"].contains(
          AX.text($0, "AXDescription") ?? AX.text($0, "AXTitle") ?? "")
    }
    guard bars.count == 1, let bar = bars.first else {
      report("no-sidebar")
      return nil
    }
    // Accessibility clients can flatten an AXRow -> AXCell -> AXStaticText
    // chain. Read the real children, keeping only the enclosing row as target.
    var rows = AX.many(bar, "AXRows", 80)
    if rows.isEmpty { rows = AX.many(bar, "AXChildren", 80).filter { AX.role($0) == "AXRow" } }
    guard !rows.isEmpty else {
      report("empty-sidebar")
      return nil
    }
    var options: [(String, URL?)] = []
    for row in rows {
      guard valid() && inFront(t.pid) else { return nil }
      var title = ""
      var location: URL?
      var nodes = [row]
      for depth in 0...3 {
        var children: [AXUIElement] = []
        for part in nodes {
          if let url = AX.url(part), route.index(of: url) != nil {
            location = url
          }
          for key in ["AXValue", "AXTitle", "AXDescription"] {
            if let name = AX.text(part, key), labels.contains(name) {
              title = name
              break
            }
          }
          if depth < 3 { children += AX.many(part, "AXChildren", 6) }
        }
        if location != nil || !title.isEmpty || children.isEmpty { break }
        nodes = Array(children.prefix(12))
      }
      options.append((title, location))
    }
    guard let anchor = route.anchor(options: options) else {
      report("no-location-row")
      return nil
    }
    let row = rows[anchor.row]
    guard AX.role(row) == "AXRow", activePicker(t, valid: valid),
      AX.many(bar, "AXRows", 80).contains(where: { CFEqual($0, row) })
        || AX.many(bar, "AXChildren", 80).contains(where: { CFEqual($0, row) }),
      valid(), inFront(t.pid)
    else {
      report("detached-sidebar")
      return nil
    }
    let result: AXError
    if AX.canSet(bar, "AXSelectedRows") {
      result = AXUIElementSetAttributeValue(bar, "AXSelectedRows" as CFString, [row] as CFArray)
    } else if AX.canSet(row, "AXSelected") {
      result = AXUIElementSetAttributeValue(row, "AXSelected" as CFString, kCFBooleanTrue)
    } else if AX.actions(row).contains("AXPress") {
      result = AXUIElementPerformAction(row, "AXPress" as CFString)
    } else {
      report("readonly-sidebar")
      return nil
    }
    report(result == .success ? "sidebar" : "sidebar-pending")
    return (result == .success || result == .cannotComplete) ? anchor.level : nil
  }

  private func locationMenu(
    _ route: DirectoryRoute, includingAncestors: Bool, in t: UploadTarget,
    valid: () -> Bool
  ) -> Int? {
    let buttons = AX.scan(t.sheet).map(\.element).filter {
      AX.role($0) == "AXPopUpButton" && AX.id($0) == "where popup"
    }
    guard buttons.count == 1, let button = buttons.first, AX.enabled(button),
      AX.many(button).allSatisfy({ AX.role($0) != "AXMenu" }),
      AX.actions(button).contains("AXPress"), activePicker(t, valid: valid)
    else {
      report("no-location-menu")
      return nil
    }
    // Menus can track synchronously. A timeout does not imply the press failed.
    AXUIElementSetMessagingTimeout(button, 0.16)
    _ = AXUIElementPerformAction(button, "AXPress" as CFString)
    let deadline = now + 0.75
    while valid() && inFront(t.pid) && now < deadline {
      guard let menu = AX.many(button).first(where: { AX.role($0) == "AXMenu" }) else {
        Thread.sleep(forTimeInterval: 0.04)
        continue
      }
      var picked = false
      defer {
        if !picked, AX.actions(menu).contains("AXCancel") {
          _ = AXUIElementPerformAction(menu, "AXCancel" as CFString)
        }
      }
      let items = AX.many(menu, "AXChildren", 64).filter {
        AX.role($0) == "AXMenuItem" && AX.id($0) == "retargetFromMenuItem:" && AX.enabled($0)
      }
      let options = items.map { (AX.text($0, "AXTitle") ?? "", AX.url($0)) }
      let choice =
        includingAncestors
        ? route.anchor(options: options)
        : PickerRules.destination(route.destination, options: options).map {
          (row: $0, level: route.folders.count - 1)
        }
      guard let choice else {
        report("no-recent-directory")
        return nil
      }
      let index = choice.row
      guard AX.actions(items[index]).contains("AXPress"),
        AX.many(button).contains(where: { CFEqual($0, menu) }),
        AX.many(menu, "AXChildren", 64).contains(where: { CFEqual($0, items[index]) }),
        AX.id(items[index]) == "retargetFromMenuItem:",
        valid(), inFront(t.pid)
      else {
        report("no-recent-directory")
        return nil
      }
      let result = AXUIElementPerformAction(items[index], "AXPress" as CFString)
      picked = result == .success || result == .cannotComplete
      report(picked ? "recent-directory" : "recent-failed")
      return picked ? choice.level : nil
    }
    report("no-location-items")
    return nil
  }

  // A name cell or icon can advertise an open action for files as well as
  // folders. Only use it on the exact next directory in the verified route.
  private func directoryAction(_ element: AXUIElement) -> String? {
    let names = AX.actions(element)
    let descriptions: Set<String> = [
      "open finder item", "打开“访达”项目", "打开访达项目", "打開 finder 項目", "打開「finder」項目",
    ]
    for name in names {
      if ["AXOpen", "AXOpenFinderItem", "AXOpenItem"].contains(name)
        || descriptions.contains(name.lowercased())
      {
        return name
      }
      var value: CFString?
      guard AXUIElementCopyActionDescription(element, name as CFString, &value) == .success,
        let title = value as String?
      else { continue }
      if descriptions.contains(title.lowercased()) { return name }
    }
    return nil
  }

  private func folderItem(_ row: AXUIElement, expected: URL) -> (AXUIElement, String)? {
    // The URL and advertised action must belong to the very same element.
    for cell in AX.many(row, "AXChildren", 3) {
      for part in AX.many(cell, "AXChildren", 5) + [cell] {
        guard let url = AX.url(part), url.path == expected.path,
          DirectoryRoute.local(url), url.hasDirectoryPath,
          let action = directoryAction(part)
        else { continue }
        return (part, action)
      }
    }
    return nil
  }

  /// A remote OpenPanel can invalidate the old name cell while responding to
  /// its action. Check the new list instead of trusting either success or failure.
  private func reachedFolder(
    _ route: DirectoryRoute, after level: Int, key: String, in t: UploadTarget,
    until deadline: TimeInterval, valid: () -> Bool
  ) -> Bool {
    let folder = route.folders[level + 1]
    while valid() && now < deadline && inFront(t.pid) {
      if let current = target(t.pid) {
        guard current.same(t) else { return false }
        if let pane = current.pane {
          let rows = pane.visibleItems(4)
          if let u = rows.lazy.compactMap(AX.rowURL).first,
            DirectoryRoute.local(u), u.deletingLastPathComponent().path == folder.path,
            route.directoryKey(folder, after: level) == key
          {
            return true
          }
        }
      }
      Thread.sleep(forTimeInterval: 0.055)
    }
    return false
  }

  // Never use the picker's confirmation button, a keyboard shortcut, a
  // double click or an absolute screen position to traverse a folder.
  private func descend(
    _ route: DirectoryRoute, from level: Int, file: File,
    in t: UploadTarget, valid: () -> Bool, progress: (PickerNotice) -> Void
  ) -> Bool {
    guard route.folders.indices.contains(level) else { return false }
    let steps = level..<(route.folders.count - 1)
    guard !steps.isEmpty else { return true }
    let deadline = now + 10
    for i in steps {
      guard valid(), inFront(t.pid), file.valid(), now < deadline else { return false }
      let parent = route.folders[i]
      let child = route.folders[i + 1]
      guard let key = route.directoryKey(child, after: i) else {
        report("unsafe-folder")
        return false
      }
      let until = min(now + 2.7, deadline)
      var moved = false
      var seenParent = false
      while now < until && valid() && inFront(t.pid) {
        guard let current = target(t.pid) else {
          if now + 2.15 < until && AX.id(t.sheet) == "open-panel" {
            Thread.sleep(forTimeInterval: 0.055)
            continue
          }
          report("lost-sheet")
          return false
        }
        guard current.same(t), let pane = current.pane else {
          report("lost-sheet")
          return false
        }
        var rows = pane.visibleItems(80)
        var first = 0
        repeat {
          for row in rows {
            guard valid(), now < until else { return false }
            guard let u = AX.rowURL(row) else { continue }
            if u.deletingLastPathComponent().path == parent.path { seenParent = true }
            guard u.path == child.path else { continue }
            guard let (element, action) = folderItem(row, expected: child) else {
              report("no-folder-action")
              return false
            }
            guard valid(), file.valid(), activePicker(t, valid: valid) else {
              report("focus-changed")
              return false
            }
            guard hasFocus(element, in: current) else {
              report("row-detached")
              return false
            }
            // Navigating back to an ancestor can highlight the child we left.
            // Accept only our exact next row or an empty selection.
            guard let selected = pane.selection,
              selected.isEmpty || (selected.count == 1 && CFEqual(selected[0], row)),
              let verified = AX.url(element), route.directoryKey(verified, after: i) == key,
              AX.rowURL(row)?.path == child.path, valid(), inFront(t.pid)
            else {
              report("folder-changed")
              return false
            }
            AXUIElementSetMessagingTimeout(element, 0.35)
            let result = AXUIElementPerformAction(element, action as CFString)
            // Never retry a folder action, including when AX reports failure.
            if result != .success { report("folder-response-\(result.rawValue)") }
            guard reachedFolder(route, after: i, key: key, in: t, until: until, valid: valid) else {
              report("folder-not-confirmed")
              return false
            }
            moved = true
            report("folder-step")
            break
          }
          if moved || first >= 600 || (!rows.isEmpty && !seenParent) { break }
          rows = pane.items(40, start: first)
          first += 40
        } while !rows.isEmpty
        if moved { break }
        if seenParent { Thread.sleep(forTimeInterval: 0.10) }
        Thread.sleep(forTimeInterval: 0.055)
      }
      guard moved else {
        report(seenParent ? "folder-not-listed" : "folder-not-reached")
        return false
      }
      if i - level >= 1 { progress(.folder(i - level + 1, steps.count)) }
    }
    report("folder-chain")
    progress(.checking)
    return true
  }

  private func navigate(
    _ f: File, in t: UploadTarget, valid: () -> Bool,
    progress: (PickerNotice) -> Void
  ) -> Bool {
    guard let folder = PickerRules.directory(f), let route = DirectoryRoute(f),
      activePicker(t, valid: valid), let pane = t.pane
    else { return false }
    let location = FolderRoute.forDirectory(f.source.url)
    report(location.rawValue)
    if location == .custom {
      // Descend directly if a verified ancestor is already displayed.
      let parents = Set(
        pane.visibleItems(24).compactMap {
          AX.rowURL($0)?.deletingLastPathComponent()
        })
      if parents.count == 1, let parent = parents.first, let level = route.index(of: parent) {
        report("current-ancestor")
        return descend(route, from: level, file: f, in: t, valid: valid, progress: progress)
      }
      if locationMenu(route, includingAncestors: false, in: t, valid: valid) != nil { return true }
    }
    if let level = sidebar(route, in: t, valid: valid) {
      return descend(route, from: level, file: f, in: t, valid: valid, progress: progress)
    }
    // The location menu also includes parents of the current folder.
    if let level = locationMenu(route, includingAncestors: true, in: t, valid: valid) {
      return descend(route, from: level, file: f, in: t, valid: valid, progress: progress)
    }
    guard activePicker(t, valid: valid), f.valid() else { return false }
    progress(.goTo)
    report("waiting-for-go-to")
    return enterDirectory(folder, file: f, from: t, valid: valid, progress: progress)
  }

  // Prove that the newly focused Go To Folder dialog belongs to this exact
  // picker (same application is not sufficient). Reject pre-existing sheets.
  private func goField(_ t: UploadTarget) -> (AXUIElement, AXUIElement)? {
    guard let app, inFront(t.pid), let focus = AX.one(app, "AXFocusedUIElement"),
      AX.role(focus) == "AXTextField", AX.id(focus) == "PathTextField",
      let go = ["AXParent", "AXTopLevelUIElement", "AXWindow"].compactMap({ AX.one(focus, $0) })
        .first(where: { AX.id($0) == "GoToWindow" }),
      AX.many(go).contains(where: { CFEqual($0, focus) })
    else { return nil }
    let nested = AX.many(t.sheet, "AXSheets", 2) + AX.many(t.sheet, "AXChildren", 24)
    var belongs = nested.contains { CFEqual($0, go) }
    var parent = AX.one(go, "AXParent")
    for _ in 0..<5 {
      guard let p = parent else { break }
      if CFEqual(p, t.sheet) {
        belongs = true
        break
      }
      parent = AX.one(p, "AXParent")
    }
    if !belongs {
      report("unrelated-navigation")
      return nil
    }
    return (go, focus)
  }

  private func directorySuggestion(_ go: AXUIElement, path: String) -> AXUIElement? {
    for scroll in AX.many(go) where AX.role(scroll) == "AXScrollArea" {
      for table in AX.many(scroll) where ["AXTable", "AXOutline"].contains(AX.role(table)) {
        var rows = AX.many(table, "AXSelectedRows", 2)
        if rows.isEmpty {
          rows = AX.many(table, "AXRows", 16).filter { AX.value($0, "AXSelected") as? Bool == true }
        }
        guard rows.count == 1 else { continue }
        for cell in AX.many(rows[0], "AXChildren", 4) {
          for part in AX.many(cell, "AXChildren", 6) {
            if PickerRules.exactDirectory(AX.id(part), path) { return rows[0] }
          }
        }
      }
    }
    return nil
  }

  private func enterDirectory(
    _ folder: String, file: File, from t: UploadTarget,
    valid: () -> Bool, progress: (PickerNotice) -> Void
  ) -> Bool {
    let opened = now + 12
    var nav: (AXUIElement, AXUIElement)?
    while now < opened && valid() && inFront(t.pid) {
      guard AX.id(t.sheet) == "open-panel", file.valid() else { return false }
      if let pair = goField(t) {
        nav = pair
        break
      }
      Thread.sleep(forTimeInterval: 0.055)
    }
    guard let (go, field) = nav, AX.canSet(field, "AXValue"), file.valid(), valid(),
      let (sameGo, sameField) = goField(t), CFEqual(sameGo, go), CFEqual(sameField, field),
      valid(), inFront(t.pid),
      AXUIElementSetAttributeValue(field, "AXValue" as CFString, folder as CFString) == .success
    else {
      report("no-directory-field")
      return false
    }
    report("folder-entered")
    let end = now + 1.25
    var suggested = false
    while now < end && valid() && inFront(t.pid) {
      guard let (active, edit) = goField(t), CFEqual(active, go), CFEqual(edit, field),
        PickerRules.exactDirectory(AX.text(field, "AXValue"), folder)
      else { return false }
      if directorySuggestion(go, path: folder) != nil {
        suggested = true
        break
      }
      Thread.sleep(forTimeInterval: 0.05)
    }
    guard suggested, file.valid(), valid(),
      let (active, edit) = goField(t), CFEqual(active, go), CFEqual(edit, field),
      PickerRules.exactDirectory(AX.text(field, "AXValue"), folder),
      let suggestion = directorySuggestion(go, path: folder)
    else {
      report("no-directory-match")
      return false
    }
    // AXConfirm is scoped to the directory editor (or its exact suggestion).
    // It is never requested on the upload sheet, a button or a file row.
    // A timeout may mean the action already succeeded. Never submit twice.
    if let control = [field, suggestion].first(where: { AX.actions($0).contains("AXConfirm") }),
      valid(), inFront(t.pid), file.valid(), let (again, focus) = goField(t),
      CFEqual(again, go), CFEqual(focus, field),
      PickerRules.exactDirectory(AX.text(field, "AXValue"), folder)
    {
      let status = AXUIElementPerformAction(control, "AXConfirm" as CFString)
      report(status == .success ? "folder-action" : "folder-action-pending")
    } else {
      report("folder-user-action")
    }
    let began = now
    var informed = false
    while now - began < 12 && valid() && inFront(t.pid) {
      if let (sheet, input) = goField(t) {
        guard CFEqual(go, sheet), CFEqual(field, input),
          PickerRules.exactDirectory(AX.text(input, "AXValue"), folder)
        else { return false }
        if !informed && now - began > 0.45 {
          progress(.confirmFolder)
          informed = true
        }
      } else if let parent = target(t.pid) {
        guard parent.same(t) else { return false }
        progress(.checking)
        return true
      }
      Thread.sleep(forTimeInterval: 0.09)
    }
    return false
  }

  // Scan the visible region first. Only enumerate additional file rows on a
  // user request. The sidebar and the browser document are never candidates.
  private func find(
    _ f: File, in t: UploadTarget, until end: TimeInterval, extended: Bool,
    valid: () -> Bool
  ) -> (Match?, Bool) {
    var here = false
    if let pane = t.pane {
      var start = 0
      var rows = pane.visibleItems(80)
      repeat {
        for row in rows {
          guard now < end, valid() else { return (nil, here) }
          guard let url = AX.rowURL(row) else { continue }
          if url.deletingLastPathComponent().standardizedFileURL.path == f.source.url.path {
            here = true
            if PickerRules.matches(url, file: f) { return (Match(pane: pane, row: row), true) }
          }
        }
        guard extended && start < 600 else { break }
        rows = pane.items(40, start: start)
        start += 40
      } while !rows.isEmpty
    }
    return (nil, here)
  }

  func choose(_ f: File, from t: UploadTarget, valid: () -> Bool, progress: (PickerNotice) -> Void)
    -> Selection
  {
    guard valid(), f.valid(), let first = target(t.pid), first.same(t),
      first.eligible(attached: true)
    else { return .stale }
    guard let pane = first.pane else { return .view }
    guard let selected = pane.selection, selected.count < 2 else { return .unsupported }
    let (direct, here) = find(f, in: first, until: now + 0.7, extended: false, valid: valid)
    var match = direct
    let searchingOtherFolder = direct == nil && !here
    if searchingOtherFolder {
      #if QA_PILOT
        return .absent
      #else
        progress(.opening)
        guard navigate(f, in: first, valid: valid, progress: progress) else { return .navigation }
      #endif
    }
    let end = now + 2.7
    while match == nil && valid() && now < end && inFront(t.pid) {
      guard f.valid() else { return .stale }
      guard let current = target(t.pid) else {
        if !here && now + 2.15 < end {
          Thread.sleep(forTimeInterval: 0.06)
          continue
        }
        return .stale
      }
      guard current.same(t) else { return .stale }
      let (found, sameFolder) = find(
        f, in: current, until: end, extended: !searchingOtherFolder || now + 2.3 < end, valid: valid
      )
      match = found
      if found != nil { break }
      if sameFolder && now + 2 < end {
        Thread.sleep(forTimeInterval: 0.12)
      } else if sameFolder {
        break
      }
      Thread.sleep(forTimeInterval: 0.07)
    }
    guard var hit = match else { return .absent }
    if searchingOtherFolder && hit.pane.kind == .icons {
      // The collection publishes the new URLs before the transition
      // finishes. Wait for the next layout, then check its identity again.
      Thread.sleep(forTimeInterval: 0.12)
    }
    // Icon tiles can be recreated as soon as the new folder finishes
    // loading. Reacquire only the exact same file before the single write.
    guard valid(), let next = target(t.pid), next.same(t), let active = next.pane,
      active.kind == hit.pane.kind, f.valid(), inFront(t.pid)
    else { return .stale }
    if (active.kind == .icons && searchingOtherFolder) || !active.same(hit.pane) || !hit.matches(f)
    {
      guard let refreshed = find(f, in: next, until: end, extended: true, valid: valid).0
      else { return .stale }
      hit = refreshed
    }
    if active.kind == .list && AX.value(hit.row, "AXEnabled") as? Bool == false {
      return .unsupported
    }
    guard
      active.select(
        hit.row,
        valid: {
          valid() && hit.matches(f) && f.valid() && self.inFront(t.pid)
        })
    else {
      report("selection-not-writable")
      return .unsupported
    }
    for _ in 0..<5 {
      guard valid(), let current = target(t.pid), current.same(t), f.valid() else { return .stale }
      if AX.enabled(current.ok), let pane = current.pane, pane.kind == active.kind,
        let row = pane.verified(f)
      {
        if valid(), inFront(t.pid), AX.actions(row).contains("AXScrollToVisible") {
          _ = AXUIElementPerformAction(row, "AXScrollToVisible" as CFString)
        }
        return .verified
      }
      Thread.sleep(forTimeInterval: 0.06)
    }
    report("selection-not-verified")
    return .unsupported
  }

}

private final class PartnerSurface: PanelSurface {
  override var isFlipped: Bool { true }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }
  func updateColors() {
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    layer?.backgroundColor =
      NSColor(
        srgbRed: dark ? 0.155 : 0.99,
        green: dark ? 0.16 : 0.99, blue: dark ? 0.174 : 0.995, alpha: 1
      ).cgColor
    layer?.borderWidth = 0.5
    layer?.borderColor = (dark ? NSColor.white : .black).withAlphaComponent(0.19).cgColor
    for child in subviews { child.needsDisplay = true }
  }
}
private final class PartnerPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  let host: PickerHost
  let total: Int
  var buttons: [SelectButton] { scroll.items.values.compactMap { $0 as? SelectButton } }
  private(set) var notice: PickerNotice?
  private weak var marked: SelectButton?
  private var clearNotice: DispatchWorkItem?
  private var pendingStep: PickerNotice?
  private let icon: NSImageView
  private let heading: NSTextField
  private static let headerCenter: CGFloat = 21
  private let actionHint = FileActionHint()
  private let dismissButton: NSButton
  private lazy var swapButton = glyph(
    L("Move suggestions to the other side"), "arrow.left.arrow.right", self, #selector(swapSide))
  let scroll = FileScrollView()
  private lazy var back = glyph(L("Previous files"), "chevron.left", self, #selector(previousPage))
  private lazy var forward = glyph(L("More files"), "chevron.right", self, #selector(nextPage))
  private var layout: Placement?
  private var swapped = false

  init(host: PickerHost, count: Int, owner: Attachment, placement: Placement) {
    self.host = host
    icon = NSImageView(
      image: NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)!)
    icon.contentTintColor = .systemTeal
    heading = NSTextField(wrappingLabelWithString: "")
    dismissButton = glyph(L("Dismiss Suggestions"), "xmark", owner, #selector(Attachment.close))
    total = count
    super.init(
      contentRect: placement.frame, styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: false)
    colorSpace = .sRGB
    hidesOnDeactivate = false
    level = .floating
    hasShadow = true
    isOpaque = false
    backgroundColor = .clear
    collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
    let surface = PartnerSurface()
    surface.onPointerExit = { [weak owner] in owner?.resumeUpdates() }
    contentView = surface
    surface.wantsLayer = true
    surface.updateColors()
    surface.layer?.cornerRadius = 16
    surface.layer?.masksToBounds = true
    surface.addSubview(icon)
    surface.addSubview(heading)
    surface.addSubview(actionHint)
    surface.addSubview(dismissButton)
    surface.addSubview(swapButton)
    surface.addSubview(scroll)
    surface.addSubview(scroll.rangeLabel)
    surface.addSubview(back)
    surface.addSubview(forward)
    scroll.onScroll = { [weak self] in
      guard let self else { return }
      self.back.isEnabled = !self.scroll.atStart
      self.forward.isEnabled = !self.scroll.atEnd
    }
    setAccessibilityLabel(L("QuickAttach · %@ suggestions", host.label))
    arrange(placement)
  }

  @objc private func previousPage() {
    scroll.move(to: ceil(scroll.position) - CGFloat(Placement.visibleCount))
  }
  @objc private func nextPage() {
    scroll.move(to: floor(scroll.position) + CGFloat(Placement.visibleCount))
  }
  @objc private func swapSide() {
    guard let layout, let alternate = layout.alternate else { return }
    swapped.toggle()
    setFrame(swapped ? alternate : layout.frame, display: true)
  }

  var isInteracting: Bool {
    (isVisible && frame.contains(NSEvent.mouseLocation))
      || buttons.contains {
        $0.isHighlighted || $0.trackingMenu || $0.feedback == .verified
          || $0.isAccessibilityFocused()
      }
  }

  // Acknowledge the click immediately. A fast selection can skip several
  // intermediate steps without flashing a succession of titles.
  func beginSelection(_ button: SelectButton) {
    show(nil)
    marked = button
    button.feedback = .working
    pendingStep = .checking
    let work = DispatchWorkItem { [weak self] in
      guard let self, let step = self.pendingStep else { return }
      self.show(step, for: self.marked)
    }
    clearNotice = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
  }

  func progress(_ step: PickerNotice) {
    if pendingStep != nil && step != .goTo && step != .confirmFolder {
      pendingStep = step
    } else {
      show(step, for: marked)
    }
  }

  func show(_ next: PickerNotice?, for button: SelectButton? = nil, onClear: (() -> Void)? = nil) {
    guard next != notice || button !== marked else { return }
    pendingStep = nil
    clearNotice?.cancel()
    clearNotice = nil
    if marked !== button { marked?.feedback = .idle }
    marked = button
    notice = next
    button?.feedback = next?.style.row ?? .idle
    updateHeader()
    guard let next else { return }
    if isVisible && NSWorkspace.shared.isVoiceOverEnabled {
      NSAccessibility.post(
        element: self, notification: .announcementRequested,
        userInfo: [
          .announcement: next.text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
    if case .result(let outcome) = next {
      let task = DispatchWorkItem { [weak self] in
        self?.show(nil)
        onClear?()
      }
      clearNotice = task
      DispatchQueue.main.asyncAfter(
        deadline: .now() + (outcome == .verified ? 2.2 : 4.5), execute: task)
    }
  }

  func reveal() {
    orderFrontRegardless()
    if scroll.hasVerticalScroller { scroll.flashScrollers() }
  }

  #if QA_PREVIEW
    func checkNotices(_ name: String) {
      guard let view = contentView, let layout, let button = scroll.items[0] as? SelectButton else {
        fatalError()
      }
      beginSelection(button)
      progress(.opening)
      precondition(notice == nil && button.feedback == .working)
      progress(.goTo)
      precondition(notice == .goTo && pendingStep == nil)
      let states: [PickerNotice] =
        [.changed, .checking, .opening, .folder(12, 24), .goTo, .confirmFolder]
        + Selection.allCases.map { .result($0) }
      for state in states {
        show(state, for: button)
        precondition(scroll.rangeLabel.isHidden && heading.stringValue == state.text)
        precondition(heading.frame.minY >= 0 && heading.frame.maxY <= scroll.frame.minY, state.text)
        precondition(button.feedback == state.style.row)
        let measured = NSTextField(wrappingLabelWithString: state.text)
        measured.font = heading.font
        let size = measured.cell!.cellSize(
          forBounds: CGRect(x: 0, y: 0, width: heading.frame.width, height: 100))
        precondition(
          size.height <= heading.bounds.height + 1, "\(state.text) \(size) \(heading.frame)")
        if state == .result(.verified) { capture(view, name + "-selected") }
        if state == .result(.absent) && layout.alternate != nil { capture(view, name + "-warning") }
        if state == .goTo && !layout.horizontal { capture(view, name + "-goto") }
      }
      beginSelection(button)
      show(.result(.verified), for: button)
      precondition(pendingStep == nil && button.feedback == .verified)
      show(nil)
      precondition(button.feedback == .idle && scroll.rangeLabel.isHidden == !scroll.canScroll)
    }
    func checkLayout() {
      guard let layout, let view = contentView else { fatalError() }
      precondition(view.bounds.size == layout.frame.size)
      for item in [icon, heading, scroll.rangeLabel, dismissButton, swapButton, back, forward]
        as [NSView] where !item.isHidden
      {
        precondition(abs(item.frame.midY - Self.headerCenter) < 0.5)
      }
      if layout.horizontal { precondition(abs(actionHint.frame.midX - view.bounds.midX) < 0.5) }
      #if !QA_PILOT
        if view.bounds.width >= 270 { precondition(heading.stringValue == L("Suggested Files")) }
      #endif
      let visible = view.subviews.filter { !$0.isHidden }
      for (index, child) in visible.enumerated() {
        precondition(view.bounds.contains(child.frame))
        precondition(!visible.prefix(index).contains { $0.frame.intersects(child.frame) })
      }
      for (index, view) in scroll.items {
        let button = view as! SelectButton
        precondition(button.tag == index && button.isEnabled)
        precondition(scroll.documentView!.bounds.contains(button.frame))
        precondition(!buttons.contains { $0 !== button && $0.frame.intersects(button.frame) })
      }
      if let alternate = layout.alternate {
        swapSide()
        precondition(frame == alternate)
        swapSide()
        precondition(frame == layout.frame)
      }
      if scroll.canScroll {
        precondition(!scroll.isShowing(total - 1))
        if layout.horizontal {
          nextPage()
          precondition(scroll.isShowing(Placement.visibleCount))
          previousPage()
          precondition(scroll.atStart)
        }
        scroll.reveal(total - 1)
        precondition(scroll.isShowing(total - 1) && scroll.items[total - 1] != nil)
        let counter = scroll.rangeLabel
        precondition(
          counter.cell!.cellSize.width <= counter.frame.width,
          "\(counter.stringValue) \(counter.cell!.cellSize) \(counter.frame)")
        scroll.move(to: 0)
      }
    }
  #endif

  // Keep the same controls, scroll offset and pinned file identities as the picker moves.
  func arrange(_ placement: Placement) {
    guard layout != placement else { return }
    let previous = layout
    layout = placement
    swapped = false
    if frame != placement.frame { setFrame(placement.frame, display: false) }
    if previous?.frame.size == placement.frame.size,
      (previous?.alternate == nil) == (placement.alternate == nil),
      previous?.horizontal == placement.horizontal
    {
      return
    }
    let w = placement.frame.width
    let h = placement.frame.height
    let horizontal = placement.horizontal
    let overlay = placement.alternate != nil
    let midY = Self.headerCenter
    let footer = placement.hasFooter ? Placement.hintHeight : 0
    let viewport = horizontal ? 50 : h - Placement.fixedHeight - footer - 6
    let wasScrollable = scroll.hasVerticalScroller
    scroll.arrange(
      frame: CGRect(x: 10, y: 40, width: w - 20, height: viewport), count: total,
      horizontal: horizontal, rowHeight: 50, gap: 6)
    swapButton.isHidden = !overlay
    let closeX = w - 38
    swapButton.frame = CGRect(x: closeX - 32, y: midY - 14, width: 30, height: 28)
    dismissButton.frame = CGRect(x: closeX, y: midY - 14, width: 30, height: 28)
    back.isHidden = !horizontal || !scroll.canScroll
    forward.isHidden = back.isHidden
    back.frame = CGRect(x: closeX - 66, y: midY - 14, width: 30, height: 28)
    forward.frame = CGRect(x: closeX - 33, y: midY - 14, width: 30, height: 28)
    if placement.hasFooter {
      actionHint.arrange(
        in: CGRect(x: 6, y: h - footer - 6, width: w - 12, height: footer), divider: true)
    } else if horizontal {
      // The strip already occupies the available height. Use its spare header space.
      let margin = min(190, (w - 168) / 2)
      actionHint.arrange(
        in: CGRect(x: margin, y: midY - 16, width: w - 2 * margin, height: 32), divider: false)
    }
    updateHeader()
    contentView?.needsDisplay = true
    if isVisible && !wasScrollable && scroll.hasVerticalScroller { scroll.flashScrollers() }
  }
  private func updateHeader() {
    guard let layout else { return }
    actionHint.isHidden = !layout.hasFooter && (!layout.horizontal || notice != nil)
    actionHint.alphaValue = notice?.style.row == .working ? 0.45 : 1
    let right =
      !back.isHidden
      ? back.frame.minX : (swapButton.isHidden ? dismissButton.frame.minX : swapButton.frame.minX)
    let narrow = right < 238
    // Keep enough space for the last page (96–100 / 100), including cell insets.
    let rangeWidth: CGFloat = narrow ? 74 : 80
    let midY = Self.headerCenter
    scroll.showsRange = notice == nil
    scroll.rangeLabel.font = .monospacedDigitSystemFont(
      ofSize: narrow ? 9.5 : 10.5, weight: .medium)
    scroll.rangeLabel.centerLine(x: right - rangeWidth, y: midY, width: rangeWidth)
    let end =
      layout.horizontal && !actionHint.isHidden
      ? actionHint.frame.minX : (scroll.rangeLabel.isHidden ? right : scroll.rangeLabel.frame.minX)
    let columns = FileColumns(width: scroll.firstRowWidth)
    let iconX = scroll.frame.minX + columns.iconCenter
    let textX = scroll.frame.minX + columns.textStart - 2  // NSTextField cell inset
    icon.isHidden = notice == nil && end - textX < 100
    icon.image = NSImage(
      systemSymbolName: notice?.style.symbol ?? "paperclip", accessibilityDescription: nil)
    icon.contentTintColor = notice?.style.tint ?? .systemTeal
    icon.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
    icon.frame = CGRect(x: iconX - 10, y: midY - 11, width: 20, height: 22)
    let start: CGFloat = icon.isHidden ? 15 : textX
    let width = end - start
    #if QA_PILOT
      let (title, shortTitle) = (L("Current Folder"), L("Recent"))
    #else
      let (title, shortTitle) = (L("Suggested Files"), L("Picks"))
    #endif
    heading.stringValue = notice?.text ?? title
    heading.maximumNumberOfLines = notice == nil ? 1 : 0
    heading.lineBreakMode = notice == nil ? .byTruncatingTail : .byWordWrapping
    heading.font = .systemFont(ofSize: notice == nil ? 14 : 13, weight: .semibold)
    if heading.intrinsicContentSize.width + 4 > width {
      if notice == nil {
        heading.font = .systemFont(ofSize: 12.5, weight: .semibold)
        if heading.intrinsicContentSize.width + 4 > width {
          heading.stringValue = shortTitle
          heading.font = .systemFont(ofSize: 13, weight: .semibold)
        }
      } else {
        heading.font = .systemFont(ofSize: 11.5, weight: .medium)
      }
    }
    heading.centerLine(x: start, y: midY, width: width)
    heading.toolTip = notice == .goTo ? L("Press ⇧⌘G to fill in the folder path.") : notice?.text
  }

}
private final class Lease {
  private let lock = NSLock()
  private var live = true
  var valid: Bool {
    lock.lock()
    defer { lock.unlock() }
    return live
  }
  func cancel() {
    lock.lock()
    live = false
    lock.unlock()
  }
}
/// Main-thread state. Cross-process reads and mutations are serialized on a worker.
final class Attachment {
  private weak var owner: App?
  private let probe = Probe(),
    worker = DispatchQueue(label: "app.quickattach.picker", qos: .userInitiated)
  private var lease = Lease(), generation = 0, pid: pid_t = 0
  private var observer: AXObserver?
  private var tokens = [NSObjectProtocol]()
  private var timer: Timer?, watchdog: DispatchWorkItem?
  private var panel: PartnerPanel?
  private var current: UploadTarget?, suppressed: AXUIElement?
  private var pending: (target: UploadTarget, deadline: TimeInterval)?
  private var followup: DispatchWorkItem?
  private var retryIndex = 0
  private var missedSignal = false, inTransition = false
  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private var rows = [Candidate]()
  private var busy = false, checking = false, active = false, enabled = false
  var choosingFile: Bool { busy || active || pending != nil || panel?.isVisible == true }
  init(_ owner: App) { self.owner = owner }
  func start() {
    guard !enabled else { return }
    enabled = true
    probe.diagnostics = owner?.diagnostics == true
    let center = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
      NSWorkspace.didWakeNotification, NSWorkspace.didTerminateApplicationNotification,
    ] {
      tokens.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
          guard let self else { return }
          if note.name == NSWorkspace.activeSpaceDidChangeNotification { self.hide() }
          self.sync()
        })
    }
    tokens.append(
      NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
      ) { [weak self] _ in
        self?.hide()
        self?.sync()
      })
    sync()
  }
  func stop() {
    enabled = false
    for token in tokens {
      NSWorkspace.shared.notificationCenter.removeObserver(token)
      NotificationCenter.default.removeObserver(token)
    }
    tokens = []
    detachObserver()
    hide()
    timer?.invalidate()
    timer = nil
    pid = 0
    suppressed = nil
  }
  func hide() {
    lease.cancel()
    lease = Lease()
    generation += 1
    busy = false
    checking = false
    watchdog?.cancel()
    followup?.cancel()
    followup = nil
    pending = nil
    retryIndex = 0
    inTransition = false
    missedSignal = false
    current = nil
    rows = []
    panel?.orderOut(nil)
    panel = nil
    if owner?.previewedSuggestion != nil { owner?.closePreview() }
    if active {
      probeLog("detached")
      active = false
    }
  }
  private var lastLog: String?
  private func probeLog(_ message: String) {
    guard message != lastLog else { return }
    lastLog = message
    owner?.logPicker(message)
  }
  private func detachObserver() {
    if let observer {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
    observer = nil
  }
  private func attachObserver(_ pid: pid_t) {
    let pointer = Unmanaged.passUnretained(self).toOpaque()
    var obs: AXObserver?
    guard
      AXObserverCreate(
        pid,
        { _, _, _, ptr in
          if let ptr {
            Unmanaged<Attachment>.fromOpaque(ptr).takeUnretainedValue().sync(signal: true)
          }
        }, &obs) == .success, let obs
    else { return }
    observer = obs
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
    worker.async {
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 0.15)
      for name in [
        "AXFocusedWindowChanged", "AXSheetCreated", "AXWindowCreated", "AXUIElementDestroyed",
        "AXMoved", "AXResized",
      ] {
        _ = AXObserverAddNotification(obs, app, name as CFString, pointer)
      }
    }
  }
  private func scheduleProbe(after delay: TimeInterval) {
    followup?.cancel()
    let revision = generation
    let task = DispatchWorkItem { [weak self] in
      guard let self, self.generation == revision, self.enabled else { return }
      self.followup = nil
      self.sync()
    }
    followup = task
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
  }

  fileprivate func resumeUpdates() {
    guard !busy, let owner, current != nil,
      !rows.elementsEqual(owner.latest, by: { $0.file == $1.file })
    else { return }
    sync()
  }

  func sync(signal: Bool = false) {
    guard enabled else { return }
    let front = NSWorkspace.shared.frontmostApplication
    var next: pid_t = 0
    if let front,
      let host = PickerHost(
        bundle: front.bundleIdentifier, app: front.bundleURL?.lastPathComponent),
      owner?.follows(host) == true, AXIsProcessTrusted()
    {
      next = front.processIdentifier
    }
    if next != pid {
      detachObserver()
      hide()
      pid = next
      timer?.invalidate()
      timer = nil
      if next != 0 {
        if owner?.latest.isEmpty == true { owner?.index.reconcile() }
        attachObserver(next)
        timer = Timer.scheduledTimer(withTimeInterval: PickerTiming.fallback, repeats: true) {
          [weak self] _ in
          self?.sync()
        }
      }
    }
    guard pid != 0, let owner, owner.canShowSuggestions else {
      if active || checking || pending != nil || followup != nil { hide() }
      return
    }
    guard !busy else { return }
    if checking {
      missedSignal = missedSignal || signal
      return
    }
    // Coalesce callbacks during the settling interval. A new sample is required
    // before displaying anything, even if the timer happens to fire early.
    if let pending, uptime < pending.deadline {
      scheduleProbe(after: pending.deadline - uptime)
      return
    }
    followup?.cancel()
    followup = nil
    checking = true
    let revision = generation
    let process = pid
    let prior = current
    let token = lease
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, self.generation == revision, self.checking else { return }
      self.hide()
      self.probeLog("probe-timeout")
    }
    watchdog = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: timeout)
    worker.async { [weak self] in
      guard let self, token.valid else { return }
      let (target, transitioning) = autoreleasepool { () -> (UploadTarget?, Bool) in
        guard let t = self.probe.target(process, forDisplay: true) else {
          return (nil, self.probe.transitioning)
        }
        let attached = prior?.same(t) == true
        guard t.eligible(attached: attached) else { return (nil, false) }
        return (t, false)
      }
      DispatchQueue.main.async {
        guard self.generation == revision else { return }
        timeout.cancel()
        self.checking = false
        let signalled = signal || self.missedSignal
        self.missedSignal = false
        guard token.valid, AXIsProcessTrusted(), let owner = self.owner,
          owner.canShowSuggestions,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == process
        else {
          self.hide()
          return
        }
        guard let target else {
          let inFlight = self.pending != nil
          self.pending = nil
          if self.active || inFlight { self.hide() }
          let justChanged = transitioning && !self.inTransition
          self.inTransition = transitioning
          if (signalled || inFlight || justChanged || (transitioning && self.retryIndex > 0))
            && self.retryIndex < PickerTiming.retries.count
          {
            self.scheduleProbe(after: PickerTiming.retries[self.retryIndex])
            self.retryIndex += 1
          } else {
            self.retryIndex = 0
          }
          return
        }
        self.retryIndex = 0
        self.inTransition = false
        if let previous = self.suppressed, CFEqual(previous, target.sheet) { return }
        self.suppressed = nil
        if let old = self.current, !old.same(target) { self.hide() }
        if self.current != nil {
          self.updateAttached(target, interacting: self.panel?.isInteracting == true)
          return
        }
        let count = owner.latest.count
        guard let placement = self.placement(target, count: count) else {
          if self.pending != nil { self.hide() }
          self.probeLog("off-screen")
          return
        }
        // Start recovery on first sight, in parallel with Safari's safety
        // interval. Do not bind names until the second check succeeds.
        if self.pending?.target.same(target) != true { owner.index.reconcile() }
        if target.host == .safari {
          guard let first = self.pending, first.target.same(target),
            first.target.bounds == target.bounds,
            target.observedAt >= first.deadline
          else {
            let deadline = PickerTiming.deadline(target.host, observedAt: target.observedAt)
            self.pending = (target, deadline)
            // Prepare an invisible, unnamed set of rows during the safety
            // interval. Do not bind file metadata or publish the window yet.
            self.prepare(target.host, count: count, at: placement)
            self.probeLog("settling")
            self.scheduleProbe(after: max(0, deadline - self.uptime))
            return
          }
        }
        self.pending = nil
        self.present(target, at: placement)
      }
    }
  }
  private func updateAttached(_ target: UploadTarget, interacting: Bool) {
    guard let previous = current, let owner, !busy else { return }
    // File equality includes the version stamp. A same-name, same-size save
    // still needs fresh button bindings. Defer reordering under the pointer.
    let incoming = owner.latest
    let changed = !rows.elementsEqual(incoming, by: { $0.file == $1.file })
    let refresh = changed && !interacting && owner.previewedSuggestion == nil
    guard let placement = placement(target, count: refresh ? incoming.count : rows.count) else {
      hide()
      return
    }
    if refresh {
      present(target, at: placement)
      return
    }
    current = target
    if previous.pane?.kind != target.pane?.kind { panel?.show(nil) }
    if panel?.notice == nil || panel?.notice == .changed {
      panel?.show(changed ? .changed : nil)
    }
    position(placement)
  }
  private func placement(_ target: UploadTarget, count: Int) -> Placement? {
    let screens = NSScreen.screens
    guard let primary = screens.first else { return nil }
    return Placement.suggestions(
      of: target.bounds, primaryHeight: primary.frame.height,
      visible: screens.map(\.visibleFrame), count: count, actionButtons: target.actionButtons)
  }
  private func position(_ placement: Placement) {
    guard let panel else { return }
    panel.arrange(placement)
    #if !QA_PREVIEW
      if !panel.isVisible {
        panel.reveal()
        active = true
        probeLog("attached")
      }
    #endif
  }
  private func present(_ t: UploadTarget, at placement: Placement) {
    guard let owner, owner.canShowSuggestions else { return }
    let anchor = current == nil ? nil : panel?.scroll.anchor(in: rows)
    rows = owner.latest
    current = t
    prepare(t.host, count: rows.count, at: placement)
    panel?.arrange(placement)
    panel?.scroll.bind(position: anchor?.restored(in: rows) ?? 0) { [weak self, rows] index, _ in
      let button = SelectButton(title: "", target: self, action: #selector(Attachment.pick(_:)))
      button.tag = index
      button.configure(rows[index], among: rows)
      button.inspect = { [weak self] row, action in self?.inspect(row, action) }
      button.isEnabled = self?.busy == false
      return button
    }
    panel?.show(nil)
    position(placement)
  }
  private func prepare(_ host: PickerHost, count: Int, at placement: Placement) {
    if panel?.host != host || panel?.total != count {
      panel?.orderOut(nil)
      panel = PartnerPanel(host: host, count: count, owner: self, placement: placement)
    }
  }
  @objc fileprivate func close() {
    suppressed = current?.sheet
    hide()
  }
  // A context menu can outlive a row refresh. Validate the original button
  // and its file stamp at action time, never the current occupant of its slot.
  private func validatedFile(_ button: SelectButton, retain: Bool) -> File? {
    guard !busy, button.isEnabled, current != nil, rows.indices.contains(button.tag),
      let owner, let panel, button.window === panel, panel.scroll.items[button.tag] === button
    else { return nil }
    let target = rows[button.tag].file
    guard owner.resolve(target, retain: retain) else {
      panel.show(.result(.stale), for: button)
      return nil
    }
    return target
  }
  private func inspect(_ button: SelectButton, _ action: SelectButton.Inspection) {
    guard let owner, let panel, let file = validatedFile(button, retain: action == .reveal) else {
      return
    }
    if owner.previewedSuggestion != nil { owner.closePreview() }
    switch action {
    case .preview: owner.previewFile(file, alongside: panel)
    case .reveal: owner.revealInFinder(file)
    }
  }
  @objc fileprivate func pick(_ button: SelectButton) {
    guard let current, let target = validatedFile(button, retain: true) else { return }
    if owner?.previewedSuggestion != nil { owner?.closePreview() }
    // Retire any in-flight observation before user navigation creates a nested sheet.
    generation += 1
    missedSignal = false
    checking = false
    let token = lease
    let revision = generation
    busy = true
    watchdog?.cancel()
    for other in panel?.buttons ?? [] {
      other.isEnabled = false
    }
    panel?.beginSelection(button)
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, self.generation == revision, self.busy else { return }
      self.close()
      self.probeLog("selection-timeout")
    }
    watchdog = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 34, execute: timeout)
    worker.async { [weak self, weak button] in
      guard let self, token.valid else { return }
      let outcome = self.probe.choose(target, from: current, valid: { token.valid }) { status in
        DispatchQueue.main.async {
          guard self.generation == revision, self.busy else { return }
          self.panel?.progress(status)
          self.probeLog("progress")
        }
      }
      DispatchQueue.main.async { [weak self, weak button] in
        guard let self, let button, self.generation == revision else { return }
        timeout.cancel()
        self.busy = false
        for other in self.panel?.buttons ?? [] {
          other.isEnabled = true
        }
        self.panel?.show(.result(outcome), for: button) { [weak self] in self?.resumeUpdates() }
        self.probeLog(String(describing: outcome))
        if outcome == .stale {
          // A replaced workbook invalidates this click, not the whole dialog.
          // Refresh the candidates, but never retry the selection on a new file.
          self.owner?.index.reconcile()
          self.sync()
        }
      }
    }
  }
}

#if QA_DISPLAY || QA_PREVIEW
  extension Attachment {
    #if QA_PREVIEW
      var previewScroll: FileScrollView? { panel?.scroll }
      func recheckFixture(interacting: Bool) -> [File] {
        guard let current else { return [] }
        updateAttached(current, interacting: interacting || panel?.isInteracting == true)
        guard let panel else { return [] }
        precondition(panel.total == rows.count)
        for button in panel.buttons {
          precondition(button.toolTip?.hasPrefix(rows[button.tag].file.url.path + "\n") == true)
        }
        if !interacting, let view = panel.contentView {
          view.layoutSubtreeIfNeeded()
          let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
          view.cacheDisplay(in: view.bounds, to: bitmap)
        }
        return rows.map(\.file)
      }
    #endif
    // Presentation-only benchmark. No AX reads, candidate actions or host input.
    func showFixture(
      on screen: NSScreen, host: PickerHost = .safari, layout: Placement? = nil,
      name: String = "suggestions"
    ) {
      let area = screen.visibleFrame
      let box = CGRect(
        x: area.midX - 440, y: NSScreen.screens[0].frame.height - area.midY - 224,
        width: 880, height: 448)
      let marker = AXUIElementCreateApplication(getpid())
      let t = UploadTarget(
        host: host, observedAt: uptime, pid: getpid(), sheet: marker, ok: marker,
        pane: PickerPane(kind: .list, container: marker), bounds: box)
      let count = owner?.latest.count ?? 0
      guard let layout = layout ?? placement(t, count: count) else {
        fatalError("The sample dialog is off screen")
      }
      if host == .safari { prepare(host, count: count, at: layout) }
      present(t, at: layout)
      #if QA_PREVIEW
        guard let panel, let view = panel.contentView else { fatalError() }
        precondition(panel.total == count)
        panel.checkLayout()
        capture(view, name)
        if name.hasPrefix("chrome-") { panel.checkNotices(name) }
      #else
        guard let panel, panel.isVisible, panel.screen == screen else {
          fatalError("The display has no room beside the sample dialog")
        }
        panel.ignoresMouseEvents = true
        panel.displayIfNeeded()
        CATransaction.flush()
      #endif
    }
  }
#endif
