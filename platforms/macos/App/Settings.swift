import AppKit
import ApplicationServices
import Shared

enum SuggestionAccess {
  case off, pending, restore, active

  var needsPermission: Bool { self == .pending || self == .restore }

  var detail: String {
    switch self {
    case .off: return L("Automatic suggestions are off.")
    case .pending: return L("Automatic suggestions need Accessibility access for QuickAttach.")
    case .restore: return L("Suggestions paused. If access is on, remove and re-add QuickAttach.")
    case .active: return L("Automatic suggestions are on.")
    }
  }
}

private final class SettingsBackground: NSView {
  override var mouseDownCanMoveWindow: Bool { true }
  override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 20, yRadius: 20).fill()
  }
}

final class SettingsGroup: NSView {
  override func draw(_ dirtyRect: NSRect) {
    let shape = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 13, yRadius: 13)
    NSColor.controlBackgroundColor.setFill()
    shape.fill()
    NSColor.separatorColor.withAlphaComponent(
      NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.55 : 0.13
    ).setStroke()
    shape.stroke()
  }
}

extension NSView {
  func settingLine(
    _ text: String, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat = 13,
    weight: NSFont.Weight = .regular, color: NSColor = .labelColor
  ) {
    let field = label(text, size, weight, color)
    field.centerLine(x: x, y: y, width: width)
    addSubview(field)
  }
  func settingSymbol(_ name: String, x: CGFloat, y: CGFloat, tint: NSColor = .secondaryLabelColor) {
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
    icon.contentTintColor = tint
    place(icon, x - 12, y - 12, 24, 24)
  }
  func separator(y: CGFloat, inset: CGFloat = 16) {
    let rule = NSBox()
    rule.boxType = .separator
    place(rule, inset, y, bounds.width - 2 * inset, 1)
  }
  func group(y: CGFloat, height: CGFloat) -> NSView {
    let card = SettingsGroup(frame: CGRect(x: 20, y: y, width: bounds.width - 40, height: height))
    addSubview(card)
    return card
  }
}

extension App {
  @objc func closePreferences() {
    if hasSettings, settings.attachedSheet == nil { settings.close() }
  }

  @objc func preferences() {
    guard canLeaveSetup(), !dragging, panel.attachedSheet == nil, settings.attachedSheet == nil
    else { return }
    attachment.hide()
    if panel.isVisible {
      previous = nil
      dismiss()
    }
    drawSettings()
    NSApp.activate(ignoringOtherApps: true)
    settings.makeKeyAndOrderFront(nil)
  }

  @objc func openShortcuts() {
    shortcutPage = true
    preferences()
  }
  @objc private func changePage(_ control: NSSegmentedControl) {
    shortcutPage = control.selectedSegment == 1
    recording = nil
    shortcutNotice = nil
    drawSettings()
  }
  func drawSettings() {
    let oldScroll = settings.contentView?.subviews.flatMap(\.subviews).compactMap {
      $0 as? NSScrollView
    }.first
    let offset =
      oldScroll.map { ($0.documentView?.bounds.height ?? 0) - $0.documentVisibleRect.maxY } ?? 0
    let view = SettingsBackground(frame: settings.contentView!.bounds)
    settings.contentView = view
    view.settingLine("QuickAttach", x: 22, y: 538, width: 135, size: 15, weight: .semibold)
    let tabs = NSSegmentedControl(
      labels: [L("General"), L("Shortcuts")], trackingMode: .selectOne,
      target: self, action: #selector(changePage(_:)))
    tabs.selectedSegment = shortcutPage ? 1 : 0
    tabs.segmentStyle = .rounded
    tabs.segmentDistribution = .fillEqually
    tabs.setAccessibilityLabel(L("QuickAttach Settings"))
    view.place(tabs, 176, 523, 212, 30)
    let close = glyph(L("Close Settings"), "xmark", self, #selector(closePreferences))
    close.toolTip = L("Close Settings  Esc")
    view.place(close, 511, 523, 32, 30)
    if shortcutPage {
      drawShortcuts(in: view)
      return
    }

    view.settingLine(L("Folders"), x: 23, y: 486, width: 230, size: 14, weight: .semibold)
    let add = NSButton(
      title: L("Add Folder…"),
      image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil)!,
      target: self, action: #selector(folderOptions(_:)))
    add.bezelStyle = .rounded
    add.sizeToFit()
    view.place(add, 544 - add.frame.width, 470, add.frame.width, 32)
    let folders = view.group(y: 309, height: 156)
    drawFolders(in: folders, offset: offset)

    let options = view.group(y: 72, height: 218)
    options.separator(y: 143)
    options.separator(y: 67)
    #if QA_PILOT
      options.settingLine(L("Safari suggestions · Pilot"), x: 17, y: 179, width: 410)
    #else
      let rowY: CGFloat = 191
      options.settingSymbol("rectangle.on.rectangle", x: 28, y: rowY)
      let access = suggestionAccess
      options.settingLine(L("Automatic suggestions"), x: 49, y: rowY, width: 178, weight: .medium)
      let menu = pickerScope.menu(
        target: self, action: #selector(changeScope(_:)), individualBrowsers: true)
      options.place(menu, 344, rowY - 14, 165, 28)
      if access.needsPermission {
        let grant = button(L("System Settings…"), self, #selector(openAccessSettings))
        grant.contentTintColor = .controlAccentColor
        grant.toolTip = Bundle.main.bundleURL.path
        options.place(grant, 353, 152, 156, 28)
      } else if access == .active {
        options.settingSymbol("checkmark.circle.fill", x: 323, y: rowY, tint: .systemGreen)
      }
      let detail: String
      switch access {
      case .off: detail = L("Use Suggested Files from the menu bar or with a shortcut.")
      case .pending: detail = L("Allow QuickAttach in Privacy & Security.")
      case .restore: detail = L("Paused. If on, remove and re-add QuickAttach.")
      case .active:
        switch pickerScope {
        case .allApps: detail = L("Suggestions are on in Finder and system file dialogs.")
        case .browsers: detail = L("Suggestions appear in Safari and Chrome.")
        default: detail = access.detail
        }
      }
      options.settingLine(
        detail, x: 49, y: 166, width: access.needsPermission ? 305 : 462, size: 12,
        color: access.needsPermission ? .labelColor : .secondaryLabelColor)
    #endif
    options.settingSymbol("rectangle.split.2x1", x: 28, y: 116)
    let compare = NSButton(
      checkboxWithTitle: L("Compare PDFs locally"), target: self,
      action: #selector(toggleCompare(_:)))
    compare.state = defaults.bool(forKey: "compare") ? .on : .off
    options.place(compare, 49, 104, 445, 24)
    options.settingLine(
      L("Only when you compare. Up to 25 MiB and 30 pages per PDF."),
      x: 49, y: 91, width: 462, size: 12, color: .secondaryLabelColor)
    if updates.enabled {
      options.settingSymbol("arrow.triangle.2.circlepath", x: 28, y: 34)
      let automatic = NSButton(
        checkboxWithTitle: L("Automatically check for updates"), target: self,
        action: #selector(setAutomaticUpdates(_:)))
      automatic.state = updates.automatic ? .on : .off
      automatic.toolTip = L(
        "Show a reminder for new versions. Download only when I choose to update.")
      options.place(automatic, 49, 22, 268, 24)
      let check = button(L("Check for Updates…"), self, #selector(checkForUpdates))
      check.contentTintColor = .controlAccentColor
      options.place(check, 331, 18, 178, 32)
    } else {
      options.settingSymbol("lock", x: 28, y: 34)
      options.settingLine(
        L("QuickAttach keeps files and suggestions on this Mac."),
        x: 49, y: 34, width: 452, size: 12, color: .secondaryLabelColor)
    }
    view.place(
      glyph(L("More Actions"), "ellipsis.circle", self, #selector(settingsOptions(_:))), 19, 20, 32,
      32)
    let version =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    view.settingLine(
      "QuickAttach " + version, x: 58, y: 36, width: 236, size: 12, color: .secondaryLabelColor)
    let recent = NSButton(title: L("Suggested Files"), target: self, action: #selector(showFiles))
    recent.bezelStyle = .rounded
    view.place(recent, 404, 20, 140, 32)
  }

  private func drawFolders(in card: NSView, offset: CGFloat) {
    let scroll = NSScrollView(frame: card.bounds.insetBy(dx: 3, dy: 3))
    scroll.drawsBackground = false
    if grants.count > 3 { FileScroller.install(in: scroll) }
    let content = NSView(
      frame: CGRect(
        x: 0, y: 0, width: scroll.contentSize.width,
        height: max(150, CGFloat(grants.count * 50))))
    if grants.isEmpty {
      content.settingSymbol("folder.badge.plus", x: content.bounds.midX, y: 91)
      let empty = label(L("Add your first folder above."), 13, .regular, .secondaryLabelColor)
      empty.alignment = .center
      content.place(empty, 12, 47, content.bounds.width - 24, 22)
    }
    for (i, g) in grants.enumerated() {
      let y = content.bounds.height - CGFloat(i * 50) - 25
      let source = g.resolve()
      let unavailable = errors.contains(g.id) || source == nil
      let location = source?.url
      let title = location?.lastPathComponent ?? L("Folder unavailable")
      if i > 0 { content.separator(y: y + 25) }
      let symbol =
        !g.enabled ? "pause.circle" : unavailable ? "exclamationmark.triangle" : "folder.fill"
      content.settingSymbol(
        symbol, x: 25, y: y,
        tint: !g.enabled ? .secondaryLabelColor : unavailable ? .systemOrange : .systemBlue)
      let name = label(title, 13, .medium)
      name.toolTip = location?.path
      name.centerLine(x: 46, y: y + 9, width: 178)
      content.addSubview(name)
      let subtitle =
        !g.enabled
        ? L("Paused")
        : unavailable
          ? L("Could not watch this folder")
          : ((location?.path ?? "") as NSString).abbreviatingWithTildeInPath
      let detail = label(subtitle, 11, .regular, .secondaryLabelColor)
      detail.toolTip = location?.path
      detail.centerLine(x: 46, y: y - 9, width: 178)
      content.addSubview(detail)
      #if !QA_PILOT
        let nested = NSButton(
          checkboxWithTitle: L("Subfolders"), target: self, action: #selector(toggleSubfolders(_:)))
        nested.state = g.includesSubfolders ? .on : .off
        nested.tag = i
        nested.toolTip = L("Include subfolders") + " · " + title
        nested.setAccessibilityLabel(nested.toolTip)
        content.place(nested, 232, y - 12, 119, 24)
      #endif
      let option = !g.enabled ? L("Resume") : unavailable ? L("Reauthorize") : L("Pause")
      let action = button(
        option, self, g.enabled && unavailable ? #selector(renew(_:)) : #selector(pause(_:)))
      action.tag = i
      action.setAccessibilityLabel(option + " " + title)
      action.contentTintColor =
        g.enabled && !unavailable ? .secondaryLabelColor : .controlAccentColor
      content.place(action, 354, y - 14, 103, 28)
      let remove = glyph(L("Remove") + " " + title, "minus.circle", self, #selector(remove(_:)))
      remove.tag = i
      content.place(remove, 462, y - 14, 32, 28)
    }
    scroll.documentView = content
    card.addSubview(scroll)
    content.scroll(
      NSPoint(x: 0, y: max(0, content.bounds.height - scroll.contentSize.height - offset)))
  }

  @objc private func folderOptions(_ b: NSButton) {
    let menu = NSMenu()
    for preset in SourcePreset.allCases {
      let item = menu.addItem(
        withTitle: preset.title + "…", action: #selector(choosePreset(_:)), keyEquivalent: "")
      item.image = NSImage(systemSymbolName: preset.symbol, accessibilityDescription: nil)
      item.target = self
      item.tag = preset.rawValue
    }
    menu.addItem(.separator())
    menu.addItem(
      withTitle: L("Other Folder") + "…", action: #selector(addFolder), keyEquivalent: ""
    ).target = self
    menu.popUp(positioning: nil, at: .zero, in: b)
  }
  @objc private func choosePreset(_ item: NSMenuItem) {
    if let url = SourcePreset(rawValue: item.tag)?.folder { choose(nil, initial: url) }
  }
  @objc private func settingsOptions(_ b: NSButton) {
    let menu = NSMenu()
    for (title, action) in [
      (L("Clear History…"), #selector(clear)), (L("Reset App…"), #selector(resetAll)),
      (L("Quit QuickAttach"), #selector(quit)),
    ] {
      menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    menu.popUp(positioning: nil, at: .zero, in: b)
  }
  @objc func changeScope(_ sender: NSPopUpButton) {
    guard let scope = PickerScope(selection: sender), scope != pickerScope else { return }
    let wasEnabled = assistEnabled
    // Revoke active click leases even if the same process is still included.
    attachment.stop()
    scope.save(in: defaults)
    updateAccess()
    if !wasEnabled && suggestionAccess.needsPermission { openAccessSettings() }
    if trusted && assistEnabled { attachment.start() }
    drawSettings()
  }
  @objc func openAccessSettings() {
    #if !QA_PILOT && !QA_SMOKE && !QA_BENCH && !QA_DRAG
      updateAccess()
      guard suggestionAccess.needsPermission else { return }
      // AX's optional prompt can be suppressed after a prior request.
      // An explicit settings button should always open the privacy pane.
      if panel.isVisible {
        previous = nil
        dismiss()
      }
      let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
      if NSWorkspace.shared.open(url) {
        accessGuide.begin()
      } else {
        // Keep the system prompt as a fallback if the privacy link fails.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        updateAccess()
      }
    #endif
  }
  @objc func addPreset(_ b: NSButton) {
    guard let preset = SourcePreset(rawValue: b.tag), let url = preset.folder else { return }
    choose(nil, initial: url)
  }
  @objc func showFiles() { show() }
  @objc func toggleCompare(_ b: NSButton) { defaults.set(b.state == .on, forKey: "compare") }
  func apply() {
    defaults.set(try? JSONEncoder().encode(grants), forKey: "sources")
    configure()
    if hasSettings { drawSettings() }
  }
  @objc func addFolder() { choose(nil) }
  @objc func renew(_ b: NSButton) { choose(b.tag) }
  @objc func toggleSubfolders(_ b: NSButton) {
    guard grants.indices.contains(b.tag) else { return }
    grants[b.tag].includesSubfolders = b.state == .on
    apply()
  }
  @objc func pause(_ b: NSButton) {
    grants[b.tag].enabled.toggle()
    apply()
  }
  @objc func remove(_ b: NSButton) {
    grants.remove(at: b.tag)
    apply()
  }
  func choose(_ i: Int?, initial: URL? = nil) {
    #if QA_PILOT
      let note = NSAlert()
      note.messageText = L(
        "Pilot only uses the sample folder. Use QuickAttach to add personal folders.")
      note.runModal()
    #else
      let p = NSOpenPanel()
      p.canChooseFiles = false
      p.canChooseDirectories = true
      p.allowsMultipleSelection = i == nil && initial == nil
      if let initial { p.directoryURL = initial }
      p.prompt = L("Add Folder")
      p.message = L("Choose a folder for suggestions.")
      let nested = NSButton(checkboxWithTitle: L("Include subfolders"), target: nil, action: nil)
      nested.state =
        (i.map { grants[$0].includesSubfolders } ?? Grant.defaultSubfolders) ? .on : .off
      nested.sizeToFit()
      p.accessoryView = nested
      p.isAccessoryViewDisclosed = true
      let parent: NSWindow = hasSettings ? settings : panel
      p.beginSheetModal(for: parent) { r in
        guard r == .OK else { return }
        var failed = false
        for url in p.urls {
          guard let g = Grant(url, includesSubfolders: nested.state == .on),
            !self.grants.enumerated().contains(where: { $0.offset != i && $0.element.key == g.key })
          else {
            failed = true
            continue
          }
          if let i, self.grants.indices.contains(i) {
            self.grants[i] = g
          } else {
            self.grants.append(g)
          }
        }
        self.apply()
        if failed {
          let alert = NSAlert()
          alert.messageText = L("Some folders are already added or unavailable.")
          alert.beginSheetModal(for: parent)
        }
      }
    #endif
  }
  @objc func clear() { wipe(false) }
  @objc func resetAll() { wipe(true) }
  func wipe(_ reset: Bool) {
    let alert = NSAlert()
    alert.messageText = reset ? L("Reset QuickAttach?") : L("Clear suggestion history?")
    alert.informativeText =
      (reset
        ? L("This removes folder access bookmarks and resets your settings. ")
        : L("QuickAttach will scan your folders again next time you open the panel. "))
      + L(
        "Original files stay in place. Temporary images are kept for at least 24 hours so other apps can read them."
      )
    alert.addButton(withTitle: L("Cancel"))
    alert.addButton(withTitle: reset ? L("Reset") : L("Clear"))
    alert.beginSheetModal(for: settings) { r in
      guard r == .alertSecondButtonReturn else { return }
      if reset {
        self.grants = []
        for key in FirstRun.preferenceKeys {
          defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: "hadBrowserAccess")
        self.bindings.reset()
        self.updates.reset()
        self.updateAccess()
        self.register()
      }
      self.configure(clear: true)
      self.maintenance()
      self.drawSettings()
    }
  }
}
