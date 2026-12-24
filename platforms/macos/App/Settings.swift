import AppKit
import ApplicationServices
import Shared

private final class SettingsBackground: NSView {
  override var mouseDownCanMoveWindow: Bool { true }
  override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
  override func draw(_ dirtyRect: NSRect) {
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let paper = NSColor(
      srgbRed: dark ? 0.15 : 0.975, green: dark ? 0.155 : 0.975,
      blue: dark ? 0.17 : 0.982, alpha: 1)
    paper.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 18, yRadius: 18).fill()
    let ink = dark ? NSColor.white : .black
    ink.withAlphaComponent(0.10).setFill()
    for y in [578, 301, 72] { NSRect(x: 24, y: y, width: 516, height: 1).fill() }
    ink.withAlphaComponent(dark ? 0.09 : 0.055).setFill()
    for r in [
      NSRect(x: 24, y: 468, width: 96, height: 30),
      NSRect(x: 128, y: 468, width: 96, height: 30),
      NSRect(x: 232, y: 468, width: 156, height: 30),
      NSRect(x: 151, y: 191, width: 105, height: 28),
    ] {
      NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
    }
  }
}

private final class SettingAction: NSButton {
  private var inside = false { didSet { needsDisplay = true } }
  var showsChevron = false
  private var hoverArea: NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(
      rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
      owner: self)
    hoverArea = area
    addTrackingArea(area)
  }
  override func mouseEntered(with event: NSEvent) { inside = true }
  override func mouseExited(with event: NSEvent) { inside = false }
  override func draw(_ dirtyRect: NSRect) {
    if isHighlighted || inside {
      (contentTintColor ?? .controlAccentColor).withAlphaComponent(isHighlighted ? 0.15 : 0.08)
        .setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font ?? NSFont.systemFont(ofSize: 13),
      .foregroundColor: contentTintColor ?? .labelColor,
    ]
    let text = title as NSString
    let size = text.size(withAttributes: attrs)
    let center = showsChevron ? bounds.midX - 7 : bounds.midX
    text.draw(
      at: NSPoint(x: center - size.width / 2, y: bounds.midY - size.height / 2),
      withAttributes: attrs)
    if showsChevron,
      let icon = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
        .withSymbolConfiguration(
          .init(pointSize: 10, weight: .semibold).applying(
            .init(paletteColors: [.secondaryLabelColor])))
    {
      let rect = NSRect(
        x: bounds.maxX - 14 - icon.size.width / 2, y: bounds.midY - icon.size.height / 2,
        width: icon.size.width, height: icon.size.height)
      icon.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
      )
    }
  }
}

private func actionButton(_ text: String, _ target: AnyObject, _ action: Selector) -> SettingAction
{
  let b = SettingAction(title: text, target: target, action: action)
  b.isBordered = false
  b.font = .systemFont(ofSize: 13, weight: .medium)
  b.setAccessibilityLabel(text)
  return b
}

// Keep AppKit's checkbox behavior, keyboard support and accessibility role.
// Draw the mark in the same color space as the rest of the utility panel.
private final class SettingCheck: NSButton {
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    let box = NSRect(x: 2, y: (bounds.height - 15) / 2, width: 15, height: 15)
    let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
    if state == .on {
      (isHighlighted ? NSColor.selectedControlColor : .controlAccentColor).setFill()
      path.fill()
      let tick = NSBezierPath()
      tick.move(to: NSPoint(x: box.minX + 3.7, y: box.midY))
      tick.line(to: NSPoint(x: box.minX + 6.5, y: box.midY + 3))
      tick.line(to: NSPoint(x: box.minX + 11.5, y: box.midY - 3.2))
      tick.lineWidth = 2
      tick.lineCapStyle = .round
      tick.lineJoinStyle = .round
      NSColor.white.setStroke()
      tick.stroke()
    } else {
      NSColor.secondaryLabelColor.setStroke()
      path.stroke()
    }
    (title as NSString).draw(
      at: NSPoint(x: 23, y: (bounds.height - 17) / 2),
      withAttributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor,
      ])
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
  func drawSettings() {
    let oldScroll = settings.contentView?.subviews.compactMap { $0 as? NSScrollView }.first
    let offset =
      oldScroll.map { ($0.documentView?.bounds.height ?? 0) - $0.documentVisibleRect.maxY } ?? 0
    let view = SettingsBackground(frame: settings.contentView!.bounds)
    func line(_ field: NSTextField, x: CGFloat, center: CGFloat, width: CGFloat) {
      field.centerLine(x: x, y: center, width: width)
      view.addSubview(field)
    }
    let headerY: CGFloat = 603
    line(label(L("QuickAttach Settings"), 14, .semibold), x: 22, center: headerY, width: 230)
    let version =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    let build = label(version, 12, .medium, .secondaryLabelColor)
    build.alignment = .right
    line(build, x: 388, center: headerY, width: 105)
    if updates.enabled {
      let check = actionButton(L("Check for Updates…"), self, #selector(checkForUpdates))
      check.contentTintColor = .controlAccentColor
      view.place(check, 268, headerY - 15, 162, 30)
      build.frame.origin.x = 431
      build.frame.size.width = 62
    }
    let close = glyph(L("Close Settings"), "xmark", self, #selector(closePreferences))
    close.toolTip = L("Close Settings  Esc")
    view.place(close, 509, headerY - 15, 32, 30)
    settings.contentView = view
    func symbol(
      _ name: String, x: CGFloat = 23, center: CGFloat, tint: NSColor = .secondaryLabelColor
    ) {
      let mark = NSImageView()
      mark.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
      mark.contentTintColor = tint
      mark.symbolConfiguration = .init(pointSize: 14, weight: .medium)
      view.place(mark, x, center - 12, 21, 24)
    }
    line(label(L("Folders"), 18, .semibold), x: 22, center: 537, width: 210)
    for option in SourcePreset.allCases {
      let b = actionButton(option.title + "…", self, #selector(addPreset(_:)))
      b.tag = option.rawValue
      b.toolTip = L("Choose the %@ folder", option.title)
      view.place(b, CGFloat(24 + option.rawValue * 104), 468, 96, 30)
    }
    let custom = actionButton(L("＋ Other Folder…"), self, #selector(addFolder))
    view.place(custom, 232, 468, 156, 30)
    let viewport = NSRect(x: 24, y: 310, width: 516, height: 144)
    let content = NSView(
      frame: NSRect(
        x: 0, y: 0, width: 496, height: max(viewport.height, CGFloat(grants.count * 48))))
    if grants.isEmpty {
      let empty = NSImageView()
      empty.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil)
      empty.symbolConfiguration = .init(pointSize: 26, weight: .regular)
      empty.contentTintColor = .secondaryLabelColor
      content.place(empty, 237, 79, 42, 34)
      let prompt = label(L("Add your first folder above."), 13, .regular, .secondaryLabelColor)
      prompt.alignment = .center
      content.place(prompt, 16, 42, 484, 24)
    }
    for (i, g) in grants.enumerated() {
      let y = content.bounds.height - CGFloat(i + 1) * 48
      let source = g.resolve()
      let location = source?.url
      let title = label(location?.lastPathComponent ?? L("Folder unavailable"), 13, .medium)
      title.toolTip = location?.path
      content.place(title, 0, y + 23, 158, 18)
      content.place(
        label(
          !g.enabled
            ? L("Paused")
            : errors.contains(g.id) || source == nil
              ? L("Could not watch this folder")
              : ((location?.path ?? "") as NSString).abbreviatingWithTildeInPath, 11,
          .regular, .secondaryLabelColor), 0, y + 7, 158, 14)
      #if !QA_PILOT
        let nested = SettingCheck(
          checkboxWithTitle: L("Subfolders"), target: self, action: #selector(toggleSubfolders(_:)))
        nested.state = g.includesSubfolders ? .on : .off
        nested.tag = i
        nested.toolTip = L("Include subfolders") + " · " + title.stringValue
        nested.setAccessibilityLabel(nested.toolTip)
        content.place(nested, 166, y + 10, 108, 28)
      #endif
      for (j, pair) in [
        (g.enabled ? L("Pause") : L("Resume"), #selector(pause(_:))),
        (L("Reauthorize"), #selector(renew(_:))),
        (L("Remove"), #selector(remove(_:))),
      ].enumerated() {
        let b = actionButton(pair.0, self, pair.1)
        if j == 2 { b.contentTintColor = .systemRed }
        b.setAccessibilityLabel(pair.0 + " " + title.stringValue)
        b.tag = i
        content.place(b, [274, 338, 432][j], y + 8, [64, 94, 64][j], 32)
      }
    }
    if content.bounds.height > viewport.height {
      let scroll = NSScrollView(frame: viewport)
      scroll.hasVerticalScroller = true
      scroll.drawsBackground = false
      scroll.documentView = content
      view.addSubview(scroll)
      content.scroll(NSPoint(x: 0, y: max(0, content.bounds.height - viewport.height - offset)))
    } else {
      content.frame.origin = viewport.origin
      view.addSubview(content)
    }
    #if QA_PILOT
      view.place(label(L("Safari suggestions · Pilot"), 14, .semibold), 24, 254, 510, 28)
    #else
      let browserY: CGFloat = 275
      symbol("globe", center: browserY)
      line(label(L("Suggest in"), 13, .semibold), x: 51, center: browserY, width: 92)
      for host in PickerHost.allCases {
        let follow = SettingCheck(
          checkboxWithTitle: host.label, target: self, action: #selector(changeAssist(_:)))
        follow.tag = host.rawValue
        follow.state = follows(host) ? .on : .off
        follow.font = .systemFont(ofSize: 13, weight: .medium)
        follow.toolTip =
          host == .safari
          ? L("Show beside Safari upload dialogs only")
          : L("Includes Chrome’s Open File command and web uploads")
        view.place(follow, host == .safari ? 149 : 252, browserY - 13, 96, 26)
      }
      if assistEnabled && !trusted {
        let grant = actionButton(L("Allow Access…"), self, #selector(openAccessSettings))
        grant.contentTintColor = .controlAccentColor
        view.place(grant, 382, browserY - 17, 163, 34)
      } else if trusted && assistEnabled {
        symbol("checkmark.circle.fill", x: 514, center: browserY, tint: .systemGreen)
      }
    #endif
    let info =
      !assistEnabled
      ? L("Browser suggestions require Accessibility access.")
      : !trusted
        ? L("Allow QuickAttach in Privacy & Security.")
        : L("Pick a suggestion, then confirm in the browser.")
    let help = label(info, 12, .regular, .secondaryLabelColor)
    line(help, x: 51, center: 251, width: 487)
    let shortcutY: CGFloat = 205
    symbol("keyboard", center: shortcutY)
    line(label(L("Shortcut"), 13, .semibold), x: 51, center: shortcutY, width: 94)
    let shortcut = shortcutTitles[shortcutIndex]
    let key = actionButton(shortcut, self, #selector(chooseKey(_:)))
    key.setAccessibilityLabel(L("Shortcut, %@", shortcut))
    key.toolTip = L("Or click the paper clip in the menu bar.")
    key.showsChevron = true
    view.place(key, 151, shortcutY - 14, 105, 28)
    if conflict {
      symbol("exclamationmark.triangle.fill", x: 263, center: shortcutY, tint: .systemOrange)
      line(
        label(L("Shortcut in use. Choose another."), 12, .medium), x: 291, center: shortcutY,
        width: 245)
    }
    let compare = SettingCheck(
      checkboxWithTitle: L("Compare PDFs locally"), target: self,
      action: #selector(toggleCompare(_:)))
    compare.state = defaults.bool(forKey: "compare") ? .on : .off
    let compareY: CGFloat = 163
    symbol("rectangle.split.2x1", center: compareY)
    view.place(compare, 51, compareY - 13, 425, 26)
    line(
      label(
        L("Only when you compare. Up to 25 MiB and 30 pages per PDF."), 12, .regular,
        .secondaryLabelColor), x: 51, center: compareY - 24, width: 470)
    let privacyY: CGFloat = 101
    if updates.enabled {
      symbol("arrow.triangle.2.circlepath", center: privacyY)
      let automatic = SettingCheck(
        checkboxWithTitle: L("Automatically check for updates"),
        target: self, action: #selector(setAutomaticUpdates(_:)))
      automatic.state = updates.automatic ? .on : .off
      automatic.toolTip = L("Check GitHub daily. Download only when you choose to update.")
      view.place(automatic, 51, privacyY - 13, 390, 26)
    } else {
      symbol("lock", center: privacyY)
      line(
        label(
          L("QuickAttach keeps files and suggestions on this Mac."), 12, .regular,
          .secondaryLabelColor), x: 51, center: privacyY, width: 486)
    }
    for (i, item) in [
      (L("Clear History…"), #selector(clear)), (L("Reset App…"), #selector(resetAll)),
      (L("Quit"), #selector(quit)),
      (L("Recent Files"), #selector(showFiles)),
    ].enumerated() {
      view.place(
        actionButton(item.0, self, item.1), [17, 126, 329, 410][i], 24, [110, 110, 80, 111][i], 34)
    }
  }
  @objc func changeAssist(_ sender: NSButton) {
    guard let host = PickerHost(rawValue: sender.tag) else { return }
    defaults.set(sender.state == .on, forKey: host.preference)
    attachment.sync()
    updateAccess()
    drawSettings()
    if sender.state == .on && !trusted {
      let alert = NSAlert()
      alert.messageText = L("Allow browser suggestions?")
      alert.informativeText = L(
        "Accessibility lets QuickAttach read and control other apps. It uses this access to find file dialogs and select files. You always confirm. You can keep using the manual panel without access."
      )
      alert.addButton(withTitle: L("Continue"))
      alert.addButton(withTitle: L("Not Now"))
      alert.beginSheetModal(for: settings) { response in
        if response == .alertFirstButtonReturn {
          self.requestAssist()
        } else {
          defaults.set(false, forKey: host.preference)
          self.updateAccess()
          self.drawSettings()
        }
      }
    }
  }
  @objc func requestAssist() {
    #if !QA_PILOT && !QA_SMOKE && !QA_BENCH && !QA_DRAG
      guard assistEnabled, !trusted else { return }
      let options =
        [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
      _ = AXIsProcessTrustedWithOptions(options)
      updateAccess()
    #endif
  }
  @objc func openAccessSettings() {
    #if !QA_PILOT && !QA_SMOKE && !QA_BENCH && !QA_DRAG
      guard assistEnabled, !trusted else { return }
      let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
      if !NSWorkspace.shared.open(url) { requestAssist() }
    #endif
  }
  @objc func addPreset(_ b: NSButton) {
    guard let preset = SourcePreset(rawValue: b.tag), let url = preset.folder else { return }
    choose(nil, initial: url)
  }
  @objc func showFiles() { show() }
  @objc func toggleCompare(_ b: NSButton) { defaults.set(b.state == .on, forKey: "compare") }
  private var shortcutTitles: [String] { HotKey.keys.map { "⌥⇧" + $0 } + [L("Off")] }
  private var shortcutIndex: Int {
    let index = defaults.integer(forKey: "hot")
    return (0...HotKey.keys.count).contains(index) ? index : 0
  }
  @objc func chooseKey(_ b: NSButton) {
    let menu = NSMenu()
    let index = shortcutIndex
    for (i, title) in shortcutTitles.enumerated() {
      let item = menu.addItem(withTitle: title, action: #selector(changeKey(_:)), keyEquivalent: "")
      item.target = self
      item.tag = i
      item.state = i == index ? .on : .off
    }
    menu.popUp(positioning: menu.item(at: index), at: NSPoint(x: 0, y: b.bounds.maxY), in: b)
  }
  @objc func changeKey(_ item: NSMenuItem) {
    defaults.set(item.tag, forKey: "hot")
    register()
    drawSettings()
  }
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
      nested.state = (i.map { grants[$0].includesSubfolders } ?? true) ? .on : .off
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
    alert.messageText = reset ? L("Reset QuickAttach?") : L("Clear recent files?")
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
