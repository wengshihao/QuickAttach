import AppKit
import ApplicationServices
import Bridge
import Shared

extension PickerScope {
  static var current: PickerScope {
    #if QA_PILOT
      return .safariOnly
    #else
      return load(defaults)
    #endif
  }

  func host(_ app: NSRunningApplication) -> PickerHost? {
    guard self != .off, app.processIdentifier != getpid(), !app.isTerminated,
      app.activationPolicy != .prohibited
    else { return nil }
    // Do not follow our own settings, authentication UI or permission pickers.
    let id = app.bundleIdentifier
    guard id != Bundle.main.bundleIdentifier,
      ![
        "com.apple.systempreferences", "com.apple.loginwindow", "com.apple.SecurityAgent",
        "com.apple.CoreServicesUIAgent", "com.apple.LocalAuthentication.UIAgent",
      ].contains(id ?? "")
    else { return nil }
    // In the default scope the only special host is Finder itself.
    if self == .allApps && id != "com.apple.finder" { return .application }
    let host =
      PickerHost(
        bundle: id, app: app.bundleURL?.lastPathComponent,
        executable: app.executableURL?.lastPathComponent) ?? .application
    return includes(host) ? host : nil
  }
}

// Never invoke the host's default button, paste from the clipboard, or
// enumerate documents. Only the focused panel and its own controls qualify.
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
  // Do not walk rows, the sidebar or a browser web area to detect an file picker.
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
        case "AXButton", "AXPopUpButton", "AXDisclosureTriangle", "AXOutline", "AXTable", "AXList",
          "AXGrid", "AXBrowser",
          "AXStaticText":
          out.append((child, kind))
        default: break
        }
      }
    }
    return out
  }
}

struct SuggestionTarget {
  let host: PickerHost
  let observedAt: TimeInterval
  let pid: pid_t, sheet: AXUIElement, ok: AXUIElement?, pane: PickerPane?, bounds: CGRect
  var actionButtons: [CGRect] = []
  func eligible(attached: Bool, knownFiles: [Candidate] = []) -> Bool {
    guard host.restrictedBrowser else { return true }
    guard let ok else { return false }
    let enabled = AX.value(ok, "AXEnabled") as? Bool
    guard enabled == true else { return enabled == false }
    // Chrome's fast display path skips the file area while OK is disabled.
    // Read only the selection if the dialog already has a choice.
    let view = pane ?? PickerPane.locate(AX.scan(sheet))
    guard let selection = view?.selection, let first = selection.first else { return false }
    var verified = false
    if !attached, let url = AX.rowURL(first) {
      // Never stat an arbitrary selection outside the user's indexed files.
      verified = knownFiles.contains {
        $0.file.url.path == url.path && PickerRules.matches(url, file: $0.file)
      }
    }
    return PickerHost.canAttach(
      confirmEnabled: enabled, alreadyAttached: attached, hasSelection: true, verifiedFile: verified
    )
  }
  func same(_ other: SuggestionTarget) -> Bool {
    host == other.host && pid == other.pid && CFEqual(sheet, other.sheet)
  }
}
// Diagnostic reasons stay private. Only a verified selection earns a checkmark.
enum Selection: CaseIterable {
  case verified, stale, unsupported, absent, view, navigation, disallowed, navigated

  var confirmed: Bool { self == .verified || self == .navigated }

  var title: String {
    switch self {
    case .verified: return L("Confirm in the dialog")
    case .navigated: return L("Folder located")
    default: return L("File not selected")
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
  private(set) var noPanel = false

  func report(_ status: String) {
    if diagnostics && status != last {
      last = status
      print("AX", status)
      fflush(stdout)
    }
  }
  func target(_ process: pid_t, forDisplay: Bool = false) -> SuggestionTarget? {
    transitioning = false
    noPanel = false
    guard AXIsProcessTrusted(),
      let front = NSWorkspace.shared.frontmostApplication,
      front.processIdentifier == process
    else { return nil }
    #if QA_VIEW_CHECK
      guard process == getpid() else { return nil }
      let host = PickerHost.application
      let scope = PickerScope.allApps
    #else
      let scope = PickerScope.current
      guard let host = scope.host(front) else { return nil }
    #endif
    if pid != process {
      pid = process
      app = AXUIElementCreateApplication(pid)
      if let app { AXUIElementSetMessagingTimeout(app, 0.14) }
    }
    guard let app else { return nil }
    // Focus can sit on the remote panel, one of its controls, or its parent
    // window. During handoff AXFocusedWindow can also be briefly absent.
    // Follow just this chain, never AXWindows or the web document.
    let focused = AX.one(app, "AXFocusedWindow")
    let win = focused ?? AX.one(app, "AXMainWindow")
    var candidates = [AXUIElement]()
    func add(_ item: AXUIElement?) {
      if let item, !candidates.contains(where: { CFEqual($0, item) }) {
        candidates.append(item)
      }
    }
    if let focus = AX.one(app, "AXFocusedUIElement") {
      if ["AXSheet", "AXWindow", "AXDialog"].contains(AX.role(focus)) { add(focus) }
      add(AX.one(focus, "AXTopLevelUIElement"))
      add(AX.one(focus, "AXWindow"))
    }
    add(win)
    let roots = candidates
    for root in roots
    where AX.role(root) == "AXWindow"
      && !["open-panel", "save-panel"].contains(AX.id(root))
    {
      let sheets = AX.many(root, "AXSheets", 2)
      for sheet in sheets { add(sheet) }
      if sheets.isEmpty {
        for child in AX.many(root, "AXChildren", 24) where AX.role(child) == "AXSheet" {
          add(child)
        }
      }
    }
    guard !candidates.isEmpty else {
      transitioning = true
      report("no-focus")
      return nil
    }
    // Prefer a sheet over its parent. Finder's desktop, Get Info and
    // preferences are not file windows. Never click through a nested sheet.
    let surfaces = candidates.compactMap { item -> (AXUIElement, PickerHost)? in
      guard let kind = PickerHost.surface(identifier: AX.id(item), role: AX.role(item), in: host),
        kind == .application || scope == .allApps
      else { return nil }
      return (item, kind)
    }
    guard let (sheet, surface) = surfaces.first(where: { $0.1 != .finder }) ?? surfaces.first else {
      noPanel =
        win != nil && !candidates.contains { AX.role($0) == "AXSheet" || AX.id($0) == "GoToWindow" }
      report("no-open-panel")
      return nil
    }
    guard let box = AX.rect(sheet), !box.isEmpty else {
      transitioning = true
      report("awaiting-geometry")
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
    if surface == .finder {
      guard let focused, CFEqual(focused, sheet),
        !candidates.contains(where: { AX.role($0) == "AXSheet" || AX.role($0) == "AXDialog" }),
        (AX.value(sheet, "AXMinimized") as? Bool) != true
      else { return nil }
      report("finder-window")
      return SuggestionTarget(
        host: .finder, observedAt: observedAt, pid: process, sheet: sheet, ok: nil, pane: nil,
        bounds: box)
    }
    if scope == .allApps && forDisplay {
      // The window can appear before its buttons or rows. Use whatever
      // geometry is available, then reacquire everything on an actual click.
      let ok = AX.one(sheet, "AXDefaultButton")
      let cancel = AX.one(sheet, "AXCancelButton")
      report(surface == .save ? "system-save-panel" : "system-open-panel")
      return SuggestionTarget(
        host: surface, observedAt: observedAt, pid: process, sheet: sheet, ok: ok, pane: nil,
        bounds: box, actionButtons: [ok, cancel].compactMap { $0.flatMap(AX.rect) })
    }
    // Only inspect deeper controls for a click or a restricted scope.
    lazy var controls = AX.scan(sheet)
    func button(_ attribute: String, _ id: String) -> AXUIElement? {
      if let item = AX.one(sheet, attribute), AX.role(item) == "AXButton", AX.id(item) == id {
        return item
      }
      return controls.first { $0.role == "AXButton" && AX.id($0.element) == id }?.element
    }
    guard let ok = button("AXDefaultButton", "OKButton"),
      let cancel = button("AXCancelButton", "CancelButton"), AX.enabled(cancel)
    else {
      transitioning = true
      report("unexpected-buttons")
      return nil
    }
    if scope == .allApps {
      return SuggestionTarget(
        host: surface, observedAt: observedAt, pid: process, sheet: sheet, ok: ok,
        pane: PickerPane.locate(controls), bounds: box)
    }
    let title = AX.text(ok, "AXTitle") ?? AX.text(ok, "AXDescription")
    let prompt =
      host == .safari && host.accepts(title: title, prompt: true)
      && controls.contains { element, role in
        role == "AXStaticText"
          && PickerHost.uploadPrompt(
            AX.text(element, "AXValue") ?? AX.text(element, "AXTitle"))
      }
    guard host.accepts(title: title, prompt: prompt) else {
      transitioning = title?.isEmpty != false || (host == .safari && !prompt)
      report("unexpected-purpose")
      return nil
    }
    let pane = forDisplay && host == .chrome ? nil : PickerPane.locate(controls)
    report(host == .safari ? "upload-sheet" : "chrome-file-sheet")
    return SuggestionTarget(
      host: host, observedAt: observedAt, pid: process, sheet: sheet, ok: ok, pane: pane,
      bounds: box, actionButtons: forDisplay ? [ok, cancel].compactMap(AX.rect) : [])
  }
  private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
  private func inFront(_ pid: pid_t) -> Bool {
    AXIsProcessTrusted() && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  }

  private func hasFocus(_ element: AXUIElement, in target: SuggestionTarget) -> Bool {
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
  private func activePicker(_ t: SuggestionTarget, valid: () -> Bool) -> Bool {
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

  private func sidebar(_ route: DirectoryRoute, in t: SuggestionTarget, valid: () -> Bool) -> Int? {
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
    _ route: DirectoryRoute, minimumLevel: Int, in t: SuggestionTarget,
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
      guard let choice = route.anchor(options: options), choice.level >= minimumLevel else {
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
    _ route: DirectoryRoute, after level: Int, key: String, in t: SuggestionTarget,
    until deadline: TimeInterval, valid: () -> Bool
  ) -> Bool {
    let folder = route.folders[level + 1]
    while valid() && now < deadline && inFront(t.pid) {
      if let current = target(t.pid) {
        guard current.same(t) else { return false }
        if let pane = current.pane {
          let rows = pane.visibleItems(12)
          if rows.lazy.compactMap(AX.rowURL).contains(where: { u in
            DirectoryRoute.local(u) && u.deletingLastPathComponent().path == folder.path
          }),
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

  // Visible rows are a cheap first pass. A remote view can return a short
  // page, including just 20 icons. Never skip the rest of a page or give up at
  // an arbitrary row number. The deadline and the sheet lease bound all reads.
  private func locate(
    _ url: URL, in t: SuggestionTarget, until end: TimeInterval, extended: Bool,
    valid: () -> Bool
  ) -> (row: AXUIElement?, here: Bool) {
    guard let pane = t.pane else { return (nil, false) }
    let parent = url.deletingLastPathComponent().path
    var here = false
    var start = 0
    var visible = true
    var rows = pane.visibleItems(80)
    repeat {
      for row in rows {
        guard now < end, valid() else { return (nil, here) }
        // Offscreen icons (including *folders*) expose only a filename. Use
        // it to scroll, then reacquire a real URL before taking any action.
        if !visible && pane.kind == .icons && here {
          let name = AX.id(row)
          if !name.isEmpty && name != url.lastPathComponent { continue }
          if name == url.lastPathComponent && !pane.isRevealed(row) {
            guard
              pane.scrollToItem(
                row,
                valid: {
                  guard valid(), let current = self.target(t.pid), current.same(t),
                    let active = current.pane, active.same(pane), let selected = active.selection,
                    selected.count < 2
                  else { return false }
                  return valid() && self.inFront(t.pid)
                })
            else { return (nil, here) }
            report("icon-scroll-requested")
            let until = min(end, now + 0.5)
            repeat {
              Thread.sleep(forTimeInterval: 0.045)
              guard valid(), let updated = target(t.pid), updated.same(t),
                let fresh = updated.pane, fresh.same(pane)
              else { return (nil, here) }
              let hit = locate(url, in: updated, until: until, extended: false, valid: valid)
              if hit.row != nil { return hit }
            } while now < until
            return (nil, here)
          }
        }
        guard let candidate = AX.rowURL(row), DirectoryRoute.local(candidate),
          candidate.deletingLastPathComponent().path == parent
        else { continue }
        here = true
        if candidate.path == url.path { return (row, true) }
      }
      guard extended && here && now < end && valid() && inFront(t.pid) else { break }
      visible = false
      rows = pane.items(48, start: start)
      start += rows.count
    } while !rows.isEmpty
    return (nil, here)
  }

  private func find(
    _ file: File, in t: SuggestionTarget, until end: TimeInterval, extended: Bool,
    valid: () -> Bool
  ) -> (Match?, Bool) {
    let hit = locate(file.url, in: t, until: end, extended: extended, valid: valid)
    guard let row = hit.row, let pane = t.pane else { return (nil, hit.here) }
    let match = Match(pane: pane, row: row)
    return (match.matches(file) ? match : nil, true)
  }

  // A parent folder can keep the item selected before the click or restore
  // the folder we just left. Only tolerate those known selections and never
  // redirect a multi-selection or an unrelated change.
  private func canDescend(
    _ pane: PickerPane, through row: AXUIElement, prior: URL?, origin: URL?, parent: URL,
    restoredIcon: AXUIElement?
  ) -> Bool {
    guard let selected = pane.selection else { return false }
    if selected.isEmpty { return true }
    guard selected.count == 1, let current = selected.first else { return false }
    if CFEqual(current, row) { return true }
    guard let url = AX.rowURL(current) else {
      // Scrolling a selected icon offscreen removes its AXURL. The same
      // element must have been independently verified before this scroll.
      return restoredIcon.map { CFEqual($0, current) } == true
    }
    return DirectoryRoute.restoredSelection(url, prior: prior, origin: origin, parent: parent)
  }

  // Acquire the next row afresh after every directory transition. A populating
  // pane can disappear for a frame or still show the *previous* folder.
  private func descend(
    _ route: DirectoryRoute, from level: Int, file: File, in t: SuggestionTarget,
    origin: URL?, prior: URL?, valid: () -> Bool
  ) -> Bool {
    guard route.folders.indices.contains(level) else { return false }
    let deadline = now + 10
    for i in level..<(route.folders.count - 1) {
      let parent = route.folders[i]
      let child = route.folders[i + 1]
      guard valid(), file.valid(), let key = route.directoryKey(child, after: i)
      else { return false }
      let until = min(now + 2.7, deadline)
      var moved = false
      while now < until && valid() && inFront(t.pid) {
        guard let current = target(t.pid) else {
          guard ["open-panel", "save-panel"].contains(AX.id(t.sheet)), !noPanel else {
            return false
          }
          Thread.sleep(forTimeInterval: 0.05)
          continue
        }
        guard current.same(t) else { return false }
        guard let pane = current.pane else {
          Thread.sleep(forTimeInterval: 0.05)
          continue
        }
        var restoredIcon: AXUIElement?
        if pane.kind == .icons, let selected = pane.selection, selected.count == 1,
          let icon = selected.first, let url = AX.rowURL(icon),
          DirectoryRoute.restoredSelection(url, prior: prior, origin: origin, parent: parent)
        {
          restoredIcon = icon
        }
        guard let row = locate(child, in: current, until: until, extended: true, valid: valid).row,
          let (element, action) = folderItem(row, expected: child)
        else {
          Thread.sleep(forTimeInterval: 0.06)
          continue
        }
        guard valid(), file.valid(), activePicker(t, valid: valid),
          hasFocus(element, in: current),
          canDescend(
            pane, through: row, prior: prior, origin: origin, parent: parent,
            restoredIcon: restoredIcon),
          let verified = AX.url(element), route.directoryKey(verified, after: i) == key,
          AX.rowURL(row)?.path == child.path, valid(), inFront(t.pid)
        else {
          report("folder-changed")
          return false
        }
        AXUIElementSetMessagingTimeout(element, 0.35)
        let result = AXUIElementPerformAction(element, action as CFString)
        // An AX error can mean that navigation destroyed the old cell.
        // Never repeat its action. Only the next directory can prove success.
        if result != .success { report("folder-response-\(result.rawValue)") }
        guard
          reachedFolder(
            route, after: i, key: key, in: t,
            until: min(deadline, max(until, now + 0.6)), valid: valid)
        else {
          report("folder-not-confirmed")
          return false
        }
        moved = true
        report("folder-step")
        break
      }
      guard moved else {
        report("folder-not-listed")
        return false
      }
    }
    return true
  }

  // Recents, search results and expanded outlines can contain unrelated
  // folders. A single matching child among them is not a navigation anchor.
  private func displayedFolder(_ pane: PickerPane) -> URL? {
    var parent: URL?
    for row in pane.visibleItems(16) {
      guard let url = AX.rowURL(row), DirectoryRoute.local(url) else { continue }
      let folder = url.deletingLastPathComponent()
      if let parent, parent.path != folder.path { return nil }
      parent = folder
    }
    return parent
  }

  // A successful sidebar write only means the request was accepted. Confirm
  // the actual destination using file URLs and the current location control.
  // Never turn this into a claim that the requested file has been selected.
  private func confirmedFolder(
    _ f: File, in t: SuggestionTarget, wait: TimeInterval = 0, valid: () -> Bool
  ) -> Bool {
    guard let route = DirectoryRoute(f) else { return false }
    let labels = route.labels(at: route.folders.count - 1)
    let deadline = now + wait
    repeat {
      guard valid(), inFront(t.pid), f.valid() else { return false }
      if let current = target(t.pid) {
        guard current.same(t) else { return false }
        if let pane = current.pane, displayedFolder(pane)?.path == route.destination.path,
          current.host == .save
            || (current.ok.map(AX.enabled) == true && pane.selection?.isEmpty == true),
          let popup = AX.scan(current.sheet).first(where: {
            $0.role == "AXPopUpButton" && AX.id($0.element) == "where popup"
          })?.element, let title = AX.text(popup, "AXValue"), labels.contains(title)
        {
          return valid() && inFront(t.pid) && f.valid()
        }
      } else if !transitioning {
        return false
      }
      if now >= deadline { break }
      Thread.sleep(forTimeInterval: 0.06)
    } while now < deadline
    return false
  }

  private func navigate(
    _ f: File, in t: SuggestionTarget, prior: URL?, valid: () -> Bool
  ) -> Bool {
    guard let route = DirectoryRoute(f), activePicker(t, valid: valid), let pane = t.pane
    else { return false }
    let origin = displayedFolder(pane)
    func follow(_ level: Int) -> Bool {
      descend(route, from: level, file: f, in: t, origin: origin, prior: prior, valid: valid)
    }
    let plan = qa_route(
      origin.flatMap(route.index) ?? -1,
      route.folders.lastIndex { FolderRoute.forDirectory($0) != .custom } ?? -1,
      origin.flatMap(route.commonAncestor) ?? -1)
    switch Int(plan.via) {
    case QA_DESCEND:
      report("current-ancestor")
      return follow(plan.level)
    case QA_MENU_FIRST:
      if let level = locationMenu(route, minimumLevel: plan.level, in: t, valid: valid) {
        return follow(level)
      }
    default: break
    }
    if let level = sidebar(route, in: t, valid: valid) { return follow(level) }
    if Int(plan.via) == QA_SIDEBAR_FIRST,
      let level = locationMenu(route, minimumLevel: 0, in: t, valid: valid)
    {
      return follow(level)
    }
    return false
  }

  /// The worker owns every AX object. Rust owns the transaction sequence and
  /// timeouts. The only mutation available on a file row is selection.
  func choose(_ file: File, from window: SuggestionTarget, valid: () -> Bool) -> Selection {
    #if QA_PILOT
      let localOnly: Int32 = 1
    #else
      let localOnly: Int32 = 0
    #endif
    let host: Int
    switch window.host {
    case .finder: host = QA_FINDER
    case .application: host = QA_OPEN
    case .save: host = QA_SAVE
    case .safari, .chrome: host = QA_BROWSER
    }
    return withoutActuallyEscaping(valid) { alive in
      let adapter = NativeSelection(self, file, window, alive)
      let raw = withExtendedLifetime(adapter) {
        qa_choose(
          Int32(host), localOnly, Unmanaged.passUnretained(adapter).toOpaque(),
          { context, op, arg, flag in
            let port = Unmanaged<NativeSelection>.fromOpaque(context!).takeUnretainedValue()
            return Int32(port.perform(Int(op), arg, flag != 0))
          }, { ProcessInfo.processInfo.systemUptime })
      }
      switch Int(raw) {
      case QA_VERIFIED: return .verified
      case QA_UNSUPPORTED: return .unsupported
      case QA_ABSENT: return .absent
      case QA_VIEW: return .view
      case QA_NAVIGATION: return .navigation
      case QA_DISALLOWED: return .disallowed
      case QA_NAVIGATED: return .navigated
      default: return .stale
      }
    }
  }

  private final class NativeSelection {
    let probe: Probe, file: File, window: SuggestionTarget, valid: () -> Bool
    var ready: SuggestionTarget?, prior: URL?, match: Match?, active: PickerPane?
    init(_ probe: Probe, _ file: File, _ window: SuggestionTarget, _ valid: @escaping () -> Bool) {
      self.probe = probe
      self.file = file
      self.window = window
      self.valid = valid
    }
    private var live: Bool { valid() && probe.inFront(window.pid) && file.valid() }
    private func expand() {
      guard window.host == .save, valid(), let save = probe.target(window.pid),
        save.same(window), save.pane == nil
      else { return }
      let toggles = AX.scan(save.sheet).filter { element, role in
        role == "AXDisclosureTriangle" && (AX.value(element, "AXValue") as? NSNumber)?.intValue == 0
          && AX.enabled(element) && AX.actions(element).contains("AXPress")
      }
      if toggles.count == 1, let toggle = toggles.first?.element,
        valid(), probe.inFront(window.pid), probe.hasFocus(toggle, in: save)
      {
        _ = AXUIElementPerformAction(toggle, "AXPress" as CFString)
      }
    }
    func perform(_ op: Int, _ value: Double, _ flag: Bool) -> Int {
      switch op {
      case QA_WAIT:
        Thread.sleep(forTimeInterval: value)
        return QA_PENDING
      case QA_TIMEOUT:
        probe.report(flag ? "selection-not-visible" : "selection-not-verified")
        return QA_PENDING
      case QA_EXPAND:
        expand()
        return QA_PENDING
      case QA_READY:
        guard live else { return QA_ABORT }
        guard let current = probe.target(window.pid) else {
          return probe.transitioning ? QA_PENDING : QA_ABORT
        }
        guard current.same(window) else { return QA_ABORT }
        guard let selected = current.pane?.selection, current.eligible(attached: true) else {
          return QA_PENDING
        }
        guard selected.count < 2 else { return QA_MULTIPLE }
        ready = current
        prior = selected.first.flatMap(AX.rowURL)
        return QA_AVAILABLE
      default: break
      }
      guard let first = ready else { return QA_ABORT }
      switch op {
      case QA_NAVIGATE:
        return probe.navigate(file, in: first, prior: prior, valid: valid) ? QA_CONFIRMED : QA_ABORT
      case QA_CONFIRM_FOLDER:
        return probe.confirmedFolder(file, in: first, wait: value, valid: valid)
          ? QA_CONFIRMED : QA_ABORT
      case QA_DIRECT, QA_SEARCH:
        let target: SuggestionTarget
        if op == QA_SEARCH {
          guard live else { return QA_ABORT }
          guard let fresh = probe.target(window.pid) else { return QA_MISSING_VIEW }
          guard fresh.same(window) else { return QA_ABORT }
          target = fresh
        } else {
          target = first
        }
        let (found, nearby) = probe.find(
          file, in: target, until: value, extended: op == QA_SEARCH, valid: valid)
        match = found
        if let found { return found.pane.kind == .icons ? QA_ICON : QA_FOUND }
        let sameFolder =
          nearby
          && (op == QA_SEARCH
            || first.pane.flatMap(probe.displayedFolder)?.path == file.source.url.path)
        return sameFolder ? QA_HERE : QA_ELSEWHERE
      case QA_REVALIDATE:
        guard var row = match, valid(), let next = probe.target(window.pid), next.same(window),
          let pane = next.pane, pane.kind == row.pane.kind, live
        else { return QA_ABORT }
        if (flag && pane.kind == .icons) || !pane.same(row.pane) || !row.matches(file) {
          guard
            let refreshed = probe.find(file, in: next, until: value, extended: true, valid: valid).0
          else { return QA_ABORT }
          row = refreshed
        }
        active = pane
        match = row
        return pane.explicitlyDisables(row.row, file: file) ? QA_DISABLED : QA_AVAILABLE
      case QA_SELECT:
        guard first.host.selectsFiles, let pane = active, let row = match else { return QA_ABORT }
        guard pane.select(row.row, valid: { self.live && row.matches(self.file) }) else {
          probe.report("selection-not-writable")
          return QA_DENIED
        }
        return QA_SELECTED
      case QA_READBACK:
        guard let active, live else { return QA_ABORT }
        guard let current = probe.target(window.pid) else {
          return probe.transitioning ? QA_MISSING_VIEW : QA_ABORT
        }
        guard current.same(window) else { return QA_ABORT }
        guard let ok = current.ok, AX.enabled(ok), let pane = current.pane,
          pane.kind == active.kind,
          let row = pane.verified(file)
        else { return QA_PENDING }
        if pane.isRevealed(row) { return QA_VISIBLE }
        guard flag else { return QA_PENDING }
        pane.reveal(row) {
          self.valid() && self.probe.inFront(self.window.pid)
            && pane.verified(self.file).map { CFEqual($0, row) } == true
        }
        return QA_REVEALING
      default: return QA_ABORT
      }
    }
  }

}
