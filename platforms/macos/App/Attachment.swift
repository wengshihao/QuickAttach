import AppKit
import ApplicationServices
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
      app.activationPolicy != .prohibited else { return nil }
    // Do not follow our own settings, authentication UI or permission pickers.
    let id = app.bundleIdentifier
    guard id != Bundle.main.bundleIdentifier,
      !["com.apple.systempreferences", "com.apple.loginwindow", "com.apple.SecurityAgent",
        "com.apple.CoreServicesUIAgent", "com.apple.LocalAuthentication.UIAgent"
      ].contains(id ?? "") else { return nil }
    // In the default scope the only special host is Finder itself.
    if self == .allApps && id != "com.apple.finder" { return .application }
    let host = PickerHost(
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
        case "AXButton", "AXPopUpButton", "AXDisclosureTriangle", "AXOutline", "AXTable", "AXList", "AXGrid", "AXBrowser",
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
    for root in roots where AX.role(root) == "AXWindow"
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
        kind == .application || scope == .allApps else { return nil }
      return (item, kind)
    }
    guard let (sheet, surface) = surfaces.first(where: { $0.1 != .finder }) ?? surfaces.first else {
      noPanel = win != nil && !candidates.contains { AX.role($0) == "AXSheet" || AX.id($0) == "GoToWindow" }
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
        (AX.value(sheet, "AXMinimized") as? Bool) != true else { return nil }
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
            guard pane.scrollToItem(row, valid: {
              guard valid(), let current = self.target(t.pid), current.same(t),
                let active = current.pane, active.same(pane), let selected = active.selection,
                selected.count < 2
              else { return false }
              return valid() && self.inFront(t.pid)
            }) else { return (nil, here) }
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
          guard ["open-panel", "save-panel"].contains(AX.id(t.sheet)), !noPanel else { return false }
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
          canDescend(pane, through: row, prior: prior, origin: origin, parent: parent,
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
        guard reachedFolder(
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
          current.host == .save || (current.ok.map(AX.enabled) == true && pane.selection?.isEmpty == true),
          let popup = AX.scan(current.sheet).first(where: {
            $0.role == "AXPopUpButton" && AX.id($0.element) == "where popup"
          })?.element, let title = AX.text(popup, "AXValue"), labels.contains(title)
        {
          return valid() && inFront(t.pid) && f.valid()
        }
      } else if !transitioning { return false }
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
    if let origin, let level = route.index(of: origin) {
      report("current-ancestor")
      return follow(level)
    }
    // A sibling directory is often reachable through the picker's own parent
    // menu. Prefer this short route to restarting at the top of Downloads.
    let systemRoot = route.folders.lastIndex { FolderRoute.forDirectory($0) != .custom }
    let shared = origin.flatMap(route.commonAncestor)
    let menuFirst = systemRoot == nil || (shared ?? 0) > (systemRoot ?? 0)
    if menuFirst {
      let minimum = systemRoot == nil ? 0 : shared ?? 0
      if let level = locationMenu(route, minimumLevel: minimum, in: t, valid: valid) {
        return follow(level)
      }
    }
    if let level = sidebar(route, in: t, valid: valid) { return follow(level) }
    if !menuFirst, let level = locationMenu(route, minimumLevel: 0, in: t, valid: valid) {
      return follow(level)
    }
    return false
  }

  func choose(_ f: File, from t: SuggestionTarget, valid: () -> Bool) -> Selection {
    guard t.host != .finder else { return .unsupported }
    // A compact Save panel has no file area. Expand its own disclosure
    // triangle only in response to a click, without touching the name field.
    if t.host == .save, valid(), let save = target(t.pid), save.same(t), save.pane == nil {
      let toggles = AX.scan(save.sheet).filter { element, role in
        role == "AXDisclosureTriangle" && (AX.value(element, "AXValue") as? NSNumber)?.intValue == 0
          && AX.enabled(element) && AX.actions(element).contains("AXPress")
      }
      if toggles.count == 1, let toggle = toggles.first?.element,
        valid(), inFront(t.pid), hasFocus(toggle, in: save)
      {
        _ = AXUIElementPerformAction(toggle, "AXPress" as CFString)
      }
    }
    // The controls can appear before the remote file view is ready.
    // Retry only reads, and never follow a new sheet after the original click.
    let deadline = now + (t.host == .save ? 1.1 : 0.55)
    var ready: (SuggestionTarget, [AXUIElement])?
    repeat {
      guard valid(), f.valid(), inFront(t.pid) else { return .stale }
      if let current = target(t.pid) {
        guard current.same(t) else { return .stale }
        if let selection = current.pane?.selection, current.eligible(attached: true) {
          guard selection.count < 2 else { return .unsupported }
          ready = (current, selection)
          break
        }
      } else if !transitioning { return .stale }
      Thread.sleep(forTimeInterval: 0.05)
    } while now < deadline
    guard let (first, selected) = ready else { return .view }
    let prior = selected.first.flatMap(AX.rowURL)
    if !first.host.selectsFiles {
      // Selecting a file in a save dialog can replace the proposed filename.
      guard first.host == .save, navigate(f, in: first, prior: prior, valid: valid),
        confirmedFolder(f, in: first, wait: 1.1, valid: valid)
      else { return .navigation }
      return .navigated
    }
    // In an Open dialog, try the file even when the current directory
    // would also be a valid choice. Only fall back to the folder after a
    // rejected/unavailable file, with an independent read of the destination.
    func unavailable(_ reason: Selection) -> Selection {
      guard first.host == .application, confirmedFolder(f, in: first, valid: valid)
      else { return reason }
      return .navigated
    }
    let (direct, nearby) = find(f, in: first, until: now + 0.7, extended: false, valid: valid)
    var match = direct
    let here = nearby && (direct != nil || first.pane.flatMap(displayedFolder)?.path == f.source.url.path)
    let searchingOtherFolder = direct == nil && !here
    if searchingOtherFolder {
      #if QA_PILOT
        return .absent
      #else
        guard navigate(f, in: first, prior: prior, valid: valid) else { return .navigation }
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
        f, in: current, until: end, extended: true, valid: valid
      )
      match = found
      if found != nil { break }
      Thread.sleep(forTimeInterval: sameFolder ? 0.14 : 0.07)
    }
    guard var hit = match else { return unavailable(.absent) }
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
    if active.explicitlyDisables(hit.row, file: f) { return unavailable(.disallowed) }
    guard
      active.select(
        hit.row,
        valid: {
          valid() && hit.matches(f) && f.valid() && self.inFront(t.pid)
        })
    else {
      report("selection-not-writable")
      return unavailable(.unsupported)
    }
    var requestedReveal = false
    let readback = now + 1.0
    repeat {
      guard valid(), f.valid(), inFront(t.pid) else { return .stale }
      guard let current = target(t.pid) else {
        guard transitioning else { return .stale }
        Thread.sleep(forTimeInterval: 0.05)
        continue
      }
      guard current.same(t) else { return .stale }
      if let ok = current.ok, AX.enabled(ok), let pane = current.pane, pane.kind == active.kind,
        let row = pane.verified(f)
      {
        if pane.isRevealed(row) { return .verified }
        if !requestedReveal {
          requestedReveal = true
          pane.reveal(row) {
            valid() && self.inFront(t.pid) && pane.verified(f).map { CFEqual($0, row) } == true
          }
        }
      }
      Thread.sleep(forTimeInterval: 0.06)
    } while now < readback
    report(requestedReveal ? "selection-not-visible" : "selection-not-verified")
    return unavailable(.unsupported)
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
  private var notice: Selection?
  private(set) var confirmation: (result: Selection, file: File, until: TimeInterval)?
  private weak var marked: SelectButton?
  private var clearNotice: DispatchWorkItem?
  private let icon: NSImageView
  private let heading: NSTextField
  private static let headerCenter: CGFloat = 21
  private let emptyMessage = label("", 12, .regular, .secondaryLabelColor)
  private let manageFolders: NSButton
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
    manageFolders = button(L("Manage Folders…"), owner, #selector(Attachment.openFolders), "folder")
    manageFolders.contentTintColor = .controlAccentColor
    emptyMessage.alignment = .center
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
    surface.layer?.cornerCurve = .continuous
    surface.layer?.cornerRadius = 16
    surface.layer?.masksToBounds = true
    surface.addSubview(icon)
    surface.addSubview(heading)
    surface.addSubview(dismissButton)
    surface.addSubview(swapButton)
    surface.addSubview(scroll)
    surface.addSubview(scroll.rangeLabel)
    surface.addSubview(back)
    surface.addSubview(forward)
    if count == 0 {
      surface.addSubview(emptyMessage)
      surface.addSubview(manageFolders)
    }
    scroll.onScroll = { [weak self] in
      guard let self else { return }
      self.back.isEnabled = !self.scroll.atStart
      self.forward.isEnabled = !self.scroll.atEnd
    }
    setAccessibilityLabel(
      (host == .application || host == .save) ? L("Suggested Files") : L("QuickAttach · %@ suggestions", host.label))
    arrange(placement)
  }

  func showEmpty(_ message: String, preparing: Bool) {
    emptyMessage.stringValue = message
    manageFolders.isHidden = preparing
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
    buttons.contains {
      $0.trackingPress || $0.isHighlighted || $0.trackingMenu
        || (NSWorkspace.shared.isVoiceOverEnabled && $0.isAccessibilityFocused())
    }
  }

  // Keep the heading and file positions stable while the system is navigating.
  // Never present implementation steps or an unverified success to the user.
  func beginSelection(_ button: SelectButton) {
    show(nil)
    marked = button
    button.feedback = .pressed
  }

  func show(
    _ next: Selection?, for button: SelectButton? = nil, file: File? = nil,
    until: TimeInterval? = nil, onClear: (() -> Void)? = nil
  ) {
    clearNotice?.cancel()
    clearNotice = nil
    marked?.feedback = .idle
    marked = nil
    confirmation = nil
    let now = ProcessInfo.processInfo.systemUptime
    let expiry = until ?? now + (next?.confirmed == true ? 2.2 : 1.6)
    if let next, next.confirmed, let file { confirmation = (next, file, expiry) }
    notice = next
    if next == .verified {
      button?.feedback = .verified
      marked = button
    }
    updateHeader()
    guard next != nil else { return }
    if until == nil && isVisible && NSWorkspace.shared.isVoiceOverEnabled {
      NSAccessibility.post(
        element: self, notification: .announcementRequested,
        userInfo: [
          .announcement: heading.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
    let task = DispatchWorkItem { [weak self] in
      self?.show(nil)
      onClear?()
    }
    clearNotice = task
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, expiry - now), execute: task)
  }

  func reveal() {
    orderFrontRegardless()
  }

  #if QA_PREVIEW
    func checkNotices(_ name: String) {
      guard let view = contentView, let button = scroll.items[0] as? SelectButton else {
        fatalError()
      }
      for outcome in Selection.allCases {
        beginSelection(button)
        precondition(notice == nil && button.feedback == .pressed)
        show(outcome, for: button)
        precondition(button.feedback == (outcome == .verified ? .verified : .idle))
        precondition(heading.frame.minY >= 0 && heading.frame.maxY <= scroll.frame.minY)
        if outcome == .verified {
          capture(view, name + "-selected")
        } else if outcome == .navigated {
          precondition(heading.stringValue == L("Folder located"))
          precondition(!button.isAccessibilitySelected())
        } else {
          precondition(heading.stringValue == L("File not selected"))
          precondition(!button.isAccessibilitySelected())
        }
        show(nil)
        precondition(button.feedback == .idle && scroll.rangeLabel.isHidden == !scroll.canScroll)
      }
    }
    func checkLayout() {
      guard let layout, let view = contentView else { fatalError() }
      precondition(view.bounds.size == layout.frame.size)
      for item in [icon, heading, scroll.rangeLabel, dismissButton, swapButton, back, forward]
        as [NSView] where !item.isHidden
      {
        precondition(abs(item.frame.midY - Self.headerCenter) < 0.5)
      }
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
    let viewport = horizontal ? 50 : h - Placement.fixedHeight - 6
    scroll.isHidden = total == 0
    if total == 0 {
      let inset = max(0, (h - 98) / 3)
      emptyMessage.centerLine(x: 6, y: 52 + inset, width: w - 12)
      manageFolders.frame = CGRect(x: 6, y: 66 + inset, width: w - 12, height: 28)
    }
    scroll.arrange(
      frame: CGRect(x: 10, y: 40, width: w - 20, height: viewport), count: max(1, total),
      horizontal: horizontal, rowHeight: 50, gap: 6)
    swapButton.isHidden = !overlay
    let closeX = w - 38
    swapButton.frame = CGRect(x: closeX - 32, y: midY - 14, width: 30, height: 28)
    dismissButton.frame = CGRect(x: closeX, y: midY - 14, width: 30, height: 28)
    back.isHidden = !horizontal || !scroll.canScroll
    forward.isHidden = back.isHidden
    back.frame = CGRect(x: closeX - 66, y: midY - 14, width: 30, height: 28)
    forward.frame = CGRect(x: closeX - 33, y: midY - 14, width: 30, height: 28)
    updateHeader()
    contentView?.needsDisplay = true
  }
  private func updateHeader() {
    guard layout != nil else { return }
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
    let end = scroll.rangeLabel.isHidden ? right : scroll.rangeLabel.frame.minX
    let columns = FileColumns(width: scroll.firstRowWidth)
    let iconX = scroll.frame.minX + columns.iconCenter
    let textX = scroll.frame.minX + columns.textStart - 2  // NSTextField cell inset
    icon.isHidden = notice == nil && end - textX < 100
    let symbol = notice == .navigated ? "folder.fill" : notice == .verified ? "checkmark.circle.fill" : "paperclip"
    icon.image = NSImage(
      systemSymbolName: symbol,
      accessibilityDescription: nil)
    icon.contentTintColor = notice?.confirmed == true ? .systemGreen : .systemTeal
    icon.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
    icon.frame = CGRect(x: iconX - 10, y: midY - 11, width: 20, height: 22)
    let start: CGFloat = icon.isHidden ? 15 : textX
    let width = end - start
    #if QA_PILOT
      let (title, shortTitle) = (L("Current Folder"), L("Recent"))
    #else
      let (title, shortTitle) = (L("Suggested Files"), L("Picks"))
    #endif
    heading.stringValue = notice?.title ?? title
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
    heading.toolTip = nil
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
  private var current: SuggestionTarget?, suppressed: AXUIElement?
  private var pending: (target: SuggestionTarget, deadline: TimeInterval)?
  private var followup: DispatchWorkItem?
  private var retryIndex = 0
  private var missedSignal = false, inTransition = false
  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private var rows = [Candidate]()
  // Suppress only the exact version that the current picker explicitly rejects.
  // Another open panel, another version, and the manual palette are independent.
  private var rejected = [String: File]()
  private func available(_ candidates: [Candidate]) -> [Candidate] {
    guard !rejected.isEmpty else { return candidates }
    rejected = rejected.filter { id, old in
      candidates.contains { $0.file.id == id && $0.file == old }
    }
    return candidates.filter { rejected[$0.file.id] == nil }
  }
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
          self.sync(signal: true)
          if note.name != NSWorkspace.didTerminateApplicationNotification {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
              self?.recoverForeground()
            }
          }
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
    if current != nil { owner?.index.setVisible(false) }
    current = nil
    rows = []
    rejected.removeAll()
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
        { _, element, name, ptr in
          if let ptr {
            let attachment = Unmanaged<Attachment>.fromOpaque(ptr).takeUnretainedValue()
            if name as String == "AXUIElementDestroyed", let dismissed = attachment.suppressed,
              CFEqual(element, dismissed)
            {
              attachment.suppressed = nil
            }
            attachment.sync(signal: true)
          }
        }, &obs) == .success, let obs
    else { return }
    observer = obs
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
    worker.async {
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 0.15)
      for name in [
        "AXFocusedWindowChanged", "AXMainWindowChanged", "AXSheetCreated", "AXWindowCreated",
        "AXUIElementDestroyed",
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
      !rows.elementsEqual(available(owner.latest), by: { $0.file == $1.file })
    else { return }
    sync()
  }

  private var foregroundProcess: pid_t {
    guard let front = NSWorkspace.shared.frontmostApplication,
      owner?.pickerScope.host(front) != nil, AXIsProcessTrusted()
    else { return 0 }
    return front.processIdentifier
  }

  // No AX traffic outside the selected scope. A missed workspace
  // notification cannot leave the observer permanently stopped at pid == 0.
  func recoverForeground() {
    guard enabled, foregroundProcess != pid || (pid != 0 && timer?.isValid != true) else { return }
    sync(signal: true)
  }

  func sync(signal: Bool = false) {
    guard enabled else { return }
    let next = foregroundProcess
    if next != pid {
      detachObserver()
      hide()
      pid = next
      timer?.invalidate()
      timer = nil
      if next != 0 {
        // Avoid waking the file scanner on every ordinary app switch.
        // A detected picker always reconciles the index below.
        if owner?.pickerScope != .allApps, owner?.cleared == false, owner?.latest.isEmpty == true {
          owner?.index.reconcile()
        }
        attachObserver(next)
      }
    }
    if pid != 0, timer?.isValid != true {
      let fallback = Timer(timeInterval: PickerTiming.fallback, repeats: true) { [weak self] _ in
        self?.sync()
      }
      RunLoop.main.add(fallback, forMode: .common)
      timer = fallback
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
    let knownFiles = owner.latest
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
      let (target, transitioning) = autoreleasepool { () -> (SuggestionTarget?, Bool) in
        func read() -> (SuggestionTarget?, Bool) {
          guard let t = self.probe.target(process, forDisplay: true) else {
            return (nil, self.probe.transitioning)
          }
          guard t.eligible(attached: prior?.same(t) == true, knownFiles: knownFiles) else {
            return (nil, true)
          }
          return (t, false)
        }
        let sample = read()
        // A view change can momentarily remove the controls. Recheck once
        // before tearing down the visible panel and losing its scroll position.
        // A closed picker, nested sheet or foreground switch never waits.
        guard sample.1, prior != nil, token.valid else { return sample }
        Thread.sleep(forTimeInterval: PickerTiming.retries[0])
        return token.valid ? read() : (nil, false)
      }
      let closed = self.probe.noPanel
      DispatchQueue.main.async {
        guard self.generation == revision else { return }
        timeout.cancel()
        self.checking = false
        let changedDuringRead = self.missedSignal
        let signalled = signal || changedDuringRead
        self.missedSignal = false
        guard token.valid, AXIsProcessTrusted(), let owner = self.owner,
          owner.canShowSuggestions,
          self.foregroundProcess == process
        else {
          self.hide()
          return
        }
        guard let target else {
          if closed { self.suppressed = nil }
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
        defer {
          if changedDuringRead, self.current != nil {
            self.scheduleProbe(after: PickerTiming.retries[0])
          }
        }
        // Finder may have just been opened by Return in the manual panel.
        // Keep its scroll position and never draw a second list over it.
        if target.host == .finder && !owner.canFollowFinder {
          if self.active { self.hide() }
          return
        }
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
        // Start recovery on first sight, in parallel with the safety
        // interval. Do not bind names until the second check succeeds.
        if self.pending?.target.same(target) != true && !owner.cleared { owner.index.reconcile() }
        if target.host == .safari {
          // Recheck purpose and OK after the safety interval on the same
          // sheet. Its frame can keep changing while the user moves it.
          guard let first = self.pending, first.target.same(target),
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
  private func updateAttached(_ target: SuggestionTarget, interacting: Bool) {
    guard let previous = current, let owner, !busy else { return }
    // File equality includes the version stamp. A same-name, same-size save
    // still needs fresh button bindings. Hover protects one row only.
    let latest = available(owner.latest)
    let incoming = panel?.scroll.following(latest, from: rows) ?? latest
    let changed = !rows.elementsEqual(incoming, by: { $0.file == $1.file })
    let refresh = changed && (!interacting || rows.isEmpty) && owner.previewedSuggestion == nil
    guard let placement = placement(target, count: refresh ? incoming.count : rows.count) else {
      hide()
      return
    }
    if refresh {
      present(target, at: placement, incoming: incoming)
      return
    }
    current = target
    if rows.isEmpty { panel?.showEmpty(emptyMessage(owner), preparing: owner.preparingFiles) }
    if previous.pane?.kind != target.pane?.kind { panel?.show(nil) }
    position(placement)
  }
  private func placement(_ target: SuggestionTarget, count: Int) -> Placement? {
    let screens = NSScreen.screens
    guard let primary = screens.first else { return nil }
    return Placement.suggestions(
      of: target.bounds, primaryHeight: primary.frame.height,
      visible: screens.map(\.visibleFrame), count: max(1, count),
      actionButtons: target.actionButtons)
  }
  private func position(_ placement: Placement) {
    guard let panel else { return }
    panel.arrange(placement)
    #if !QA_PREVIEW
      if !panel.isVisible || !panel.isOnActiveSpace {
        panel.reveal()
        active = true
        probeLog("attached")
      }
    #endif
  }
  private func present(_ t: SuggestionTarget, at placement: Placement, incoming: [Candidate]? = nil) {
    guard let owner, owner.canShowSuggestions else { return }
    if t.host == .finder {
      guard owner.canFollowFinder else { return }
    } else {
      owner.yieldToFileDialog()
    }
    let anchor = current == nil ? nil : panel?.scroll.anchor(in: rows)
    let confirmation = current?.same(t) == true ? panel?.confirmation : nil
    if current == nil { owner.index.setVisible(true) }
    rows = incoming ?? available(owner.latest)
    current = t
    prepare(t.host, count: rows.count, at: placement)
    panel?.arrange(placement)
    if rows.isEmpty {
      panel?.showEmpty(emptyMessage(owner), preparing: owner.preparingFiles)
      position(placement)
      return
    }
    panel?.scroll.bind(position: anchor?.restored(in: rows) ?? 0) { [weak self, rows] index, _ in
      let button = SelectButton(title: "", target: self, action: #selector(Attachment.pick(_:)))
      button.tag = index
      button.configure(rows[index], among: rows)
      button.inspect = { [weak self] row, action in self?.inspect(row, action) }
      button.isEnabled = self?.busy == false
      return button
    }
    // An index refresh can replace every button while confirmation is still
    // visible. Preserve only the same file version and the original expiry.
    if let confirmation, confirmation.until > uptime,
      let index = rows.firstIndex(where: { $0.file == confirmation.file })
    {
      panel?.show(confirmation.result, for: panel?.scroll.items[index] as? SelectButton,
        file: confirmation.file, until: confirmation.until)
    } else {
      panel?.show(nil)
    }
    position(placement)
  }
  private func emptyMessage(_ app: App) -> String {
    if app.preparingFiles { return L("Finding files…") }
    if app.grants.isEmpty { return L("Choose your folders") }
    if !app.errors.isEmpty { return L("Check folder access") }
    if app.grants.allSatisfy({ !$0.enabled }) { return L("All folders are paused") }
    return L("No suggestions yet")
  }
  @objc fileprivate func openFolders() { owner?.preferences() }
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
  private func boundFile(_ button: SelectButton) -> File? {
    guard !busy, button.isEnabled, current != nil, rows.indices.contains(button.tag),
      let owner, let panel, button.window === panel, panel.scroll.items[button.tag] === button
    else { return nil }
    let target = rows[button.tag].file
    guard PickerRules.eligible(target, grants: owner.grants) else { return nil }
    return target
  }
  private func inspect(_ button: SelectButton, _ action: SelectButton.Inspection) {
    guard let owner, let panel, let file = boundFile(button),
      owner.resolve(file, retain: action == .reveal)
    else { return }
    if owner.previewedSuggestion != nil { owner.closePreview() }
    switch action {
    case .preview: owner.previewFile(file, alongside: panel)
    case .reveal: owner.revealInFinder(file)
    }
  }
  // Finder owns its tabs and selection. Use the same native reveal action
  // as Return, without opening the document or asking for Automation access.
  private func revealFromFinder(_ file: File, in window: SuggestionTarget) {
    let token = lease
    worker.async { [weak self] in
      guard let self, token.valid,
        let fresh = PickerRules.stableVersion(of: file, valid: { token.valid }),
        let front = self.probe.target(window.pid), front.same(window)
      else { return }
      DispatchQueue.main.async {
        guard token.valid, self.current?.same(window) == true,
          self.foregroundProcess == window.pid, let owner = self.owner, owner.canFollowFinder,
          owner.resolve(fresh, retain: true) else { return }
        owner.revealInFinder(fresh)
      }
    }
  }

  @objc fileprivate func pick(_ button: SelectButton) {
    guard let current, let target = boundFile(button) else { return }
    if current.host == .finder {
      revealFromFinder(target, in: current)
      return
    }
    if target.temporary, owner?.resolve(target, retain: true) != true { return }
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
      // Only an explicit dismissal suppresses the rest of this sheet.
      self.hide()
      self.probeLog("selection-timeout")
      self.sync()
    }
    watchdog = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 16, execute: timeout)
    worker.async { [weak self] in
      guard let self, token.valid else { return }
      let stable = PickerRules.stableVersion(of: target, valid: { token.valid })
      let outcome = stable.map {
        self.probe.choose($0, from: current, valid: { token.valid })
      } ?? .stale
      let changed = !target.valid()
      DispatchQueue.main.async { [weak self] in
        guard let self, self.generation == revision else { return }
        timeout.cancel()
        self.busy = false
        for other in self.panel?.buttons ?? [] {
          other.isEnabled = true
        }
        self.probeLog(String(describing: outcome))
        if changed { self.owner?.index.reconcile() }
        if outcome == .disallowed || (changed && outcome != .verified) {
          self.panel?.show(nil)
          self.rejected[target.id] = target
          // Drop a vanished or disabled row immediately, before the next scan.
          // Never carry this click over to a replacement or the next row.
          self.updateAttached(current, interacting: false)
        } else if outcome == .stale {
          self.panel?.show(nil)
        } else {
          let button = self.rows.firstIndex(where: { $0.file == stable })
            .flatMap { self.panel?.scroll.items[$0] as? SelectButton }
          self.panel?.show(outcome, for: button, file: stable) { [weak self] in self?.resumeUpdates() }
        }
        self.sync()
      }
    }
  }
}

#if QA_DISPLAY || QA_PREVIEW
  extension Attachment {
    #if QA_PREVIEW
      var previewScroll: FileScrollView? { panel?.scroll }
      func confirmFixture(_ button: SelectButton) {
        precondition(panel?.scroll.items[button.tag] === button)
        panel?.show(.verified, for: button, file: rows[button.tag].file)
      }
      func rejectFixture(_ file: File) {
        rejected[file.id] = file
      }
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
      let t = SuggestionTarget(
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
