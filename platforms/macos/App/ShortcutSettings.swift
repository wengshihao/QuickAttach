import AppKit

extension App {
  func drawShortcuts(in view: NSView) {
    view.settingLine(L("System-wide"), x: 23, y: 486, width: 267, size: 14, weight: .semibold)
    let global = view.group(y: 397, height: 68)
    global.settingSymbol("keyboard", x: 28, y: 34)
    global.settingLine(L("Show QuickAttach"), x: 49, y: 34, width: 213, weight: .medium)
    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    let titles = HotKey.keys.map { "⌥⇧" + ($0 == "Space" ? L("Space") : $0) } + [L("Off")]
    popup.addItems(withTitles: titles)
    let hotIndex = defaults.integer(forKey: "hot")
    popup.selectItem(at: titles.indices.contains(hotIndex) ? hotIndex : 0)
    popup.target = self
    popup.action = #selector(changeHotKey(_:))
    popup.setAccessibilityLabel(L("Show QuickAttach"))
    global.place(popup, 377, 18, 130, 32)
    if conflict {
      global.settingSymbol("exclamationmark.triangle.fill", x: 352, y: 34, tint: .systemOrange)
    }

    view.settingLine(L("Suggested Files"), x: 23, y: 360, width: 223, size: 14, weight: .semibold)
    let reset = button(L("Restore Defaults"), self, #selector(resetShortcuts))
    reset.contentTintColor = .controlAccentColor
    reset.alignment = .right
    view.place(reset, 388, 346, 152, 28)
    let local = view.group(y: 86, height: 250)
    for (i, command) in FileCommand.allCases.enumerated() {
      let y = 225 - CGFloat(50 * i)
      if i > 0 { local.separator(y: y + 25) }
      let check = NSButton(
        checkboxWithTitle: command.title, target: self, action: #selector(toggleShortcut(_:)))
      check.state = bindings.enabled(command) ? .on : .off
      check.tag = i
      check.setAccessibilityLabel(L("Enable shortcut for %@", command.title))
      local.place(check, 18, y - 12, 305, 24)
      let capturing = recording == command
      let key = NSButton(
        title: capturing ? L("Press keys…") : bindings.shortcut(command).display,
        target: self, action: #selector(recordShortcut(_:)))
      key.tag = i
      key.bezelStyle = .rounded
      key.isEnabled = capturing || bindings.enabled(command)
      key.setAccessibilityLabel(L("Change shortcut for %@", command.title))
      key.toolTip = L("Click and press a new shortcut.")
      if capturing { key.bezelColor = .controlAccentColor }
      local.place(key, 377, y - 16, 130, 32)
    }
    let problem = shortcutNotice ?? (conflict ? L("Shortcut in use. Choose another.") : nil)
    let message =
      problem
      ?? (recording != nil
        ? L("Press a letter, Space or Return. Esc cancels.")
        : L("Click a key to change it. Uncheck an action to turn off its shortcut."))
    view.settingLine(
      message, x: 23, y: 49, width: 520, size: 12,
      color: problem == nil ? .secondaryLabelColor : .systemRed)
  }

  @objc private func changeHotKey(_ popup: NSPopUpButton) {
    recording = nil
    let index = popup.indexOfSelectedItem
    if HotKey.keys.indices.contains(index) {
      let key = HotKey.keys[index]
      let proposed = FileShortcut(key == "Space" ? " " : key.lowercased(), [.option, .shift])
      if bindings.action(for: proposed) != nil {
        shortcutNotice = L("Shortcut in use. Choose another.")
        drawSettings()
        return
      }
    }
    shortcutNotice = nil
    defaults.set(index, forKey: "hot")
    register()
    drawSettings()
  }

  @objc func toggleShortcut(_ sender: NSButton) {
    let command = FileCommand.allCases[sender.tag]
    recording = nil
    discardCache()
    let saved = bindings.set(
      command, shortcut: bindings.shortcut(command), enabled: sender.state == .on)
    shortcutNotice = saved ? nil : L("Shortcut in use. Choose another.")
    // If its old key was reassigned, let the user record a new one directly.
    if !saved { recording = command }
    drawSettings()
  }

  @objc func recordShortcut(_ sender: NSButton) {
    let command = FileCommand.allCases[sender.tag]
    recording = recording == command ? nil : command
    shortcutNotice = nil
    drawSettings()
  }

  func captureShortcut(_ event: NSEvent) -> Bool {
    guard shortcutPage, let command = recording, settings.attachedSheet == nil else { return false }
    guard !event.isARepeat else { return true }
    shortcutNotice = nil
    if event.keyCode == 53 {
      recording = nil
    } else if let shortcut = FileShortcut(event) {
      discardCache()
      if bindings.set(command, shortcut: shortcut, enabled: true) {
        recording = nil
      } else {
        shortcutNotice = L("Shortcut in use. Choose another.")
      }
    } else {
      shortcutNotice = L("Press a letter, Space or Return. Esc cancels.")
    }
    drawSettings()
    return true
  }

  @objc func resetShortcuts() {
    recording = nil
    shortcutNotice = nil
    bindings.reset()
    discardCache()
    drawSettings()
  }
}
