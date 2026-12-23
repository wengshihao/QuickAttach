import AppKit
import ApplicationServices
import Shared

// All coordinates returned by AX are top-left relative to the primary screen.
enum Placement {
  static func side(of ax: CGRect, primaryHeight: CGFloat, visible: [CGRect], size: CGSize)
    -> CGRect?
  {
    let frame = CGRect(x: ax.minX, y: primaryHeight - ax.maxY, width: ax.width, height: ax.height)
    guard frame.width >= 300, frame.height >= 150,
      let screen = visible.first(where: { $0.contains(frame) })
    else { return nil }
    let y = min(screen.maxY - size.height, max(screen.minY, frame.maxY - size.height))
    let x = min(screen.maxX - size.width, max(screen.minX, frame.midX - size.width / 2))
    let origins = [
      CGPoint(x: frame.maxX + 10, y: y), CGPoint(x: frame.minX - size.width - 10, y: y),
      CGPoint(x: x, y: frame.minY - size.height - 10), CGPoint(x: x, y: frame.maxY + 10),
    ]
    return origins.map { CGRect(origin: $0, size: size) }.first {
      screen.contains($0) && !$0.intersects(frame)
    }
  }
}

// Allowlisted native file sheets. Never invoke the host's default button, paste
// from the clipboard or inspect the web document.
private enum AX {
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
        case "AXGroup", "AXSplitGroup", "AXScrollArea", "AXUnknown", "AXBrowser":
          if queue.count < 70 { queue.append(child) }
        case "AXButton", "AXPopUpButton", "AXOutline", "AXTable", "AXList", "AXStaticText":
          out.append((child, kind))
        default: break
        }
      }
    }
    return out
  }
}

private struct UploadTarget {
  let host: PickerHost
  let observedAt: TimeInterval
  let pid: pid_t, sheet: AXUIElement, ok: AXUIElement, lists: [AXUIElement], bounds: CGRect
  func eligible(attached: Bool) -> Bool {
    let enabled = AX.value(ok, "AXEnabled") as? Bool
    return PickerHost.canAttach(
      confirmEnabled: enabled, alreadyAttached: attached,
      hasSingleSelection: attached && enabled == true && lists.count == 1
        && AX.many(lists[0], "AXSelectedRows", 2).count == 1)
  }
  func same(_ other: UploadTarget) -> Bool {
    host == other.host && pid == other.pid && CFEqual(sheet, other.sheet)
  }
}
private enum Selection: String {
  case verified = "Selected. Check the file before confirming."
  case stale = "File changed. Choose again."
  case unsupported = "Check the selection in the dialog."
  case absent = "Check the folder or allowed file type."
  case view = "Switch the dialog to List View and retry."
  case navigation = "Use the file dialog to continue."
}
private struct Match {
  let list: AXUIElement, row: AXUIElement
  func matches(_ f: File) -> Bool {
    guard let u = AX.rowURL(row) else { return false }
    return PickerRules.matches(u, file: f)
  }
  func verified(_ f: File) -> Bool {
    let rows = AX.many(list, "AXSelectedRows", 2)
    guard rows.count == 1, CFEqual(rows[0], row), matches(f), f.valid() else { return false }
    return (AX.value(row, "AXSelected") as? Bool) == true
  }
}

private final class Probe {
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
  func target(_ browser: pid_t) -> UploadTarget? {
    transitioning = false
    guard AXIsProcessTrusted(),
      let front = NSWorkspace.shared.frontmostApplication,
      front.processIdentifier == browser,
      let host = PickerHost(bundle: front.bundleIdentifier, app: front.bundleURL?.lastPathComponent)
    else { return nil }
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
    let lists = controls.filter {
      ["AXOutline", "AXTable"].contains($0.role) && AX.id($0.element) == "ListView"
    }.map(\.element)
    guard lists.count <= 1 else {
      report("ambiguous-list")
      return nil
    }
    report(host == .safari ? "upload-sheet" : "chrome-file-sheet")
    return UploadTarget(
      host: host, observedAt: observedAt, pid: browser, sheet: sheet, ok: ok, lists: lists,
      bounds: box)
  }
  private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
  private func inFront(_ pid: pid_t) -> Bool {
    AXIsProcessTrusted() && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  }

  private func hasFocus(_ element: AXUIElement, in sheet: AXUIElement) -> Bool {
    if let top = AX.one(element, "AXTopLevelUIElement"), CFEqual(top, sheet) { return true }
    var node: AXUIElement? = element
    for _ in 0..<12 {
      guard let current = node else { break }
      if CFEqual(current, sheet) { return true }
      if AX.role(current) == "AXWebArea" { return false }
      node = AX.one(current, "AXParent")
    }
    return false
  }

  // This picker is hosted remotely. Address only directory controls belonging
  // to it. A title is useful for navigation but is never proof of a file.
  private func activePicker(_ t: UploadTarget, valid: () -> Bool) -> Bool {
    guard valid(), let current = target(t.pid), current.same(t), !current.lists.isEmpty,
      let app, let focus = AX.one(app, "AXFocusedUIElement"),
      AX.id(focus) != "PathTextField", hasFocus(focus, in: current.sheet)
    else { return false }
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

  // Native list view exposes a distinct "Open Finder item" action on the
  // name cell. It is also available on files. Keep the only call here and
  // bind it to a verified immediate ancestor, never to a candidate row.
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
        if let list = current.lists.first {
          var rows = AX.many(list, "AXRows", 4)
          if rows.isEmpty { rows = AX.many(list, "AXVisibleRows", 4) }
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
    in t: UploadTarget, valid: () -> Bool, progress: (String) -> Void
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
        guard current.same(t), let list = current.lists.first else {
          report("lost-sheet")
          return false
        }
        var rows = AX.many(list, "AXVisibleRows", 80)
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
            guard hasFocus(element, in: t.sheet) else {
              report("row-detached")
              return false
            }
            // Navigating back to an ancestor can highlight the child we left.
            // Accept only our exact next row or an empty selection.
            let selected = AX.many(list, "AXSelectedRows", 2)
            guard selected.isEmpty || (selected.count == 1 && CFEqual(selected[0], row)),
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
          rows = AX.many(list, "AXRows", 40, start: first)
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
      if i - level >= 1 { progress(L("Opening folder %ld of %ld…", i - level + 1, steps.count)) }
    }
    report("folder-chain")
    progress(L("Checking file…"))
    return true
  }

  private func navigate(
    _ f: File, in t: UploadTarget, valid: () -> Bool,
    progress: (String) -> Void
  ) -> Bool {
    guard let folder = PickerRules.directory(f), let route = DirectoryRoute(f),
      activePicker(t, valid: valid), let list = t.lists.first
    else { return false }
    let location = FolderRoute.forDirectory(f.source.url)
    report(location.rawValue)
    if location == .custom {
      // Descend directly if a verified ancestor is already displayed.
      let parents = Set(
        AX.many(list, "AXVisibleRows", 24).compactMap {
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
    progress(L("Press ⇧⌘G to fill in the folder path."))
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
    valid: () -> Bool, progress: (String) -> Void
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
          progress(L("Confirm the folder to select the file."))
          informed = true
        }
      } else if let parent = target(t.pid) {
        guard parent.same(t) else { return false }
        progress(L("Checking file…"))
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
    for list in t.lists {
      let visible = AX.many(list, "AXVisibleRows", 80)
      var start = 0
      var rows = visible
      repeat {
        for row in rows {
          guard now < end, valid() else { return (nil, here) }
          guard let url = AX.rowURL(row) else { continue }
          if url.deletingLastPathComponent().standardizedFileURL.path == f.source.url.path {
            here = true
            if PickerRules.matches(url, file: f) { return (Match(list: list, row: row), true) }
          }
        }
        guard start < (extended ? 600 : 0) || (visible.isEmpty && start == 0) else { break }
        rows = AX.many(list, "AXRows", 40, start: start)
        start += 40
      } while !rows.isEmpty
    }
    return (nil, here)
  }

  func choose(_ f: File, from t: UploadTarget, valid: () -> Bool, progress: (String) -> Void)
    -> Selection
  {
    guard valid(), f.valid(), let first = target(t.pid), first.same(t),
      first.eligible(attached: true)
    else { return .stale }
    guard let list = first.lists.first else { return .view }
    guard AX.many(list, "AXSelectedRows", 2).count < 2 else { return .unsupported }
    let (direct, here) = find(f, in: first, until: now + 0.7, extended: false, valid: valid)
    var match = direct
    let searchingOtherFolder = direct == nil && !here
    if searchingOtherFolder {
      #if QA_PILOT
        return .absent
      #else
        progress(L("Opening folder…"))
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
    guard let hit = match else { return .absent }
    let setRows = AX.canSet(hit.list, "AXSelectedRows")
    guard setRows || AX.canSet(hit.row, "AXSelected") else { return .unsupported }
    guard valid(), let next = target(t.pid), next.same(t),
      next.lists.contains(where: { CFEqual(hit.list, $0) }),
      hit.matches(f), f.valid(), valid(), inFront(t.pid)
    else { return .stale }
    if AX.value(hit.row, "AXEnabled") as? Bool == false { return .unsupported }
    guard AX.many(hit.list, "AXSelectedRows", 2).count < 2, valid(), inFront(t.pid) else {
      return .unsupported
    }
    let r =
      setRows
      ? AXUIElementSetAttributeValue(hit.list, "AXSelectedRows" as CFString, [hit.row] as CFArray)
      : AXUIElementSetAttributeValue(hit.row, "AXSelected" as CFString, kCFBooleanTrue)
    guard r == .success else { return .unsupported }
    for _ in 0..<5 {
      guard valid(), let current = target(t.pid), current.same(t), f.valid() else { return .stale }
      if AX.enabled(current.ok), current.lists.contains(where: { CFEqual($0, hit.list) }),
        hit.verified(f)
      {
        if valid(), inFront(t.pid), AX.actions(hit.row).contains("AXScrollToVisible") {
          _ = AXUIElementPerformAction(hit.row, "AXScrollToVisible" as CFString)
        }
        return .verified
      }
      Thread.sleep(forTimeInterval: 0.06)
    }
    return .unsupported
  }

}

private final class PartnerSurface: NSView {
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
  private var panel: PartnerPanel?, hint: NSTextField?
  private var current: UploadTarget?, suppressed: AXUIElement?
  private var pending: (target: UploadTarget, deadline: TimeInterval)?
  private var followup: DispatchWorkItem?
  private var retryIndex = 0
  private var missedSignal = false, inTransition = false
  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private var rows = [Candidate]()
  private var busy = false, checking = false, active = false, enabled = false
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
    hint = nil
    if active {
      probeLog("detached")
      active = false
    }
  }
  private func probeLog(_ message: String) {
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
        attachObserver(next)
        timer = Timer.scheduledTimer(withTimeInterval: PickerTiming.fallback, repeats: true) {
          [weak self] _ in
          self?.sync()
        }
      }
    }
    guard pid != 0, let owner, !owner.panel.isVisible, !owner.hasSettings,
      !owner.latest.isEmpty
    else {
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
        guard let t = self.probe.target(process) else {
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
          !owner.panel.isVisible, !owner.hasSettings, !owner.latest.isEmpty,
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
        if let previous = self.current {
          self.current = target
          if previous.lists.isEmpty != target.lists.isEmpty {
            for item in self.panel?.contentView?.subviews ?? [] {
              (item as? SelectButton)?.isEnabled = !target.lists.isEmpty
            }
            self.hint?.stringValue =
              target.lists.isEmpty ? L(Selection.view.rawValue) : target.host.caption
          }
          self.position(target)
          return
        }
        if target.host == .safari {
          guard let first = self.pending, first.target.same(target),
            first.target.bounds == target.bounds,
            target.observedAt >= first.deadline
          else {
            let deadline = PickerTiming.deadline(target.host, observedAt: target.observedAt)
            self.pending = (target, deadline)
            // Prepare an invisible, unnamed set of rows during the safety
            // interval. Do not bind file metadata or publish the window yet.
            self.prepare(target.host, count: min(5, owner.latest.count))
            self.probeLog("settling")
            self.scheduleProbe(after: max(0, deadline - self.uptime))
            return
          }
        }
        self.pending = nil
        self.present(target)
      }
    }
  }
  private func position(_ t: UploadTarget) {
    guard let panel, let primary = NSScreen.screens.first,
      let frame = Placement.side(
        of: t.bounds, primaryHeight: primary.frame.height,
        visible: NSScreen.screens.map(\.visibleFrame), size: panel.frame.size)
    else {
      hide()
      return
    }
    if panel.frame != frame { panel.setFrame(frame, display: true) }
    if !panel.isVisible {
      panel.orderFrontRegardless()
      active = true
      probeLog("attached")
    }
  }
  private func present(_ t: UploadTarget) {
    guard let owner, !owner.panel.isVisible, !owner.hasSettings else { return }
    rows = Array(owner.latest.prefix(5))
    guard !rows.isEmpty else { return }
    current = t
    if panel == nil || panel?.frame.height != CGFloat(rows.count) * 56 + 79 {
      prepare(t.host, count: rows.count)
    }
    for case let b as SelectButton in panel?.contentView?.subviews ?? [] {
      b.configure(rows[b.tag], among: rows)
      b.isEnabled = !t.lists.isEmpty
    }
    #if !QA_PILOT
      hint?.stringValue = t.lists.isEmpty ? L(Selection.view.rawValue) : t.host.caption
    #endif
    #if !QA_PREVIEW
      position(t)
    #endif
  }
  private func prepare(_ host: PickerHost, count: Int) {
    let w: CGFloat = 300
    let h = CGFloat(count) * 56 + 79
    let p = PartnerPanel(
      contentRect: CGRect(x: 0, y: 0, width: w, height: h),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    p.colorSpace = .sRGB
    p.hidesOnDeactivate = false
    p.level = .floating
    p.hasShadow = true
    p.isOpaque = false
    p.backgroundColor = .clear
    p.collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
    let v = PartnerSurface()
    p.contentView = v
    v.wantsLayer = true
    v.updateColors()
    v.layer?.cornerRadius = 16
    v.layer?.masksToBounds = true
    let icon = NSImageView(
      image: NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)!)
    icon.contentTintColor = .systemTeal
    v.place(icon, 12, 10, 20, 22)
    v.place(label(host.heading, 14, .semibold), 38, 10, 211, 22)
    v.place(glyph(L("Dismiss Suggestions"), "xmark", self, #selector(close)), 258, 6, 30, 28)
    for i in 0..<count {
      let b = SelectButton(title: "", target: self, action: #selector(pick(_:)))
      b.tag = i
      b.isEnabled = false
      v.place(b, 10, 39 + CGFloat(i) * 56, w - 20, 50)
    }
    #if QA_PILOT
      let caption = L("Current folder only · You confirm")
    #else
      let caption = host.caption
    #endif
    let note = label(caption, 11.5, .regular, .secondaryLabelColor)
    v.place(note, 14, h - 30, w - 28, 20)
    hint = note
    self.panel = p
    p.setAccessibilityLabel(L("QuickAttach · %@ suggestions", host.label))
  }
  @objc private func close() {
    suppressed = current?.sheet
    hide()
  }
  @objc private func pick(_ button: SelectButton) {
    guard !busy, let current, rows.indices.contains(button.tag), let owner, button.window === panel
    else { return }
    let target = rows[button.tag].file
    guard owner.resolve(target, retain: true) else {
      hint?.stringValue = L(Selection.stale.rawValue)
      return
    }
    // Retire any in-flight observation before user navigation creates a nested sheet.
    generation += 1
    missedSignal = false
    checking = false
    let token = lease
    let revision = generation
    busy = true
    watchdog?.cancel()
    for other in panel?.contentView?.subviews.compactMap({ $0 as? SelectButton }) ?? [] {
      other.verified = false
      other.isEnabled = false
    }
    hint?.stringValue = L("Verifying selection…")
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
          self.hint?.stringValue = status
          self.probeLog("progress")
        }
      }
      DispatchQueue.main.async { [weak self, weak button] in
        guard let self, let button, self.generation == revision else { return }
        timeout.cancel()
        self.busy = false
        for other in self.panel?.contentView?.subviews.compactMap({ $0 as? SelectButton }) ?? [] {
          other.isEnabled = true
        }
        self.hint?.stringValue = L(outcome.rawValue)
        self.probeLog(String(describing: outcome))
        if outcome == .verified {
          button.verified = true
          DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self, weak button] in
            guard let self, let button, self.generation == revision, !self.busy,
              self.hint?.stringValue == L(outcome.rawValue)
            else { return }
            button.verified = false
            self.hint?.stringValue = L("Review and confirm in the file dialog.")
          }
        }
        if outcome == .stale { self.close() }
      }
    }
  }
}

#if QA_DISPLAY || QA_PREVIEW
  extension Attachment {
    // Presentation-only benchmark. No AX reads, candidate actions or host input.
    func showFixture(on screen: NSScreen) {
      let area = screen.visibleFrame
      let box = CGRect(
        x: area.midX - 440, y: NSScreen.screens[0].frame.height - area.midY - 224,
        width: 880, height: 448)
      let marker = AXUIElementCreateApplication(getpid())
      let t = UploadTarget(
        host: .safari, observedAt: uptime, pid: getpid(), sheet: marker, ok: marker,
        lists: [marker], bounds: box)
      #if QA_PREVIEW
        prepare(t.host, count: min(5, owner?.latest.count ?? 0))
      #endif
      present(t)
      #if QA_PREVIEW
        guard let panel else { fatalError() }
        capture(panel.contentView!, "suggestions")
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
