import AppKit
import Shared

/// These bindings only run in our own palette. The system file picker keeps
/// its own Space and Return behavior, including final confirmation.
enum FileCommand: String, CaseIterable {
  case preview, finder, compare, copyPath, paste

  var enabledByDefault: Bool { self != .copyPath && self != .paste }

  var title: String {
    switch self {
    case .preview: return L("Preview")
    case .finder: return L("Show in Finder")
    case .copyPath: return L("Copy File Path")
    case .paste: return L("Create PNG from Clipboard")
    case .compare: return L("Compare PDFs…")
    }
  }

  var symbol: String {
    switch self {
    case .preview: return "eye"
    case .finder: return "folder"
    case .copyPath: return "doc.on.doc"
    case .paste: return "clipboard"
    case .compare: return "rectangle.split.2x1"
    }
  }

  var standard: FileShortcut {
    switch self {
    case .preview: return FileShortcut(" ")
    case .finder: return FileShortcut("\r")
    case .copyPath: return FileShortcut("c", [.option, .command])
    case .paste: return FileShortcut("v", [.shift, .command])
    case .compare: return FileShortcut("d", .command)
    }
  }
}

struct FileShortcut: Equatable, Codable {
  let key: String
  private let flags: UInt
  var modifiers: NSEvent.ModifierFlags { .init(rawValue: flags) }
  static let mask: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

  init(_ key: String, _ flags: NSEvent.ModifierFlags = []) {
    self.key = key
    self.flags = flags.intersection(Self.mask).rawValue
  }

  init?(_ event: NSEvent) {
    let key: String
    switch event.keyCode {
    case 49: key = " "
    case 36, 76: key = "\r"
    default:
      guard let character = event.charactersIgnoringModifiers?.lowercased(),
        character.count == 1, let letter = character.first, letter.isASCII,
        letter.isLetter || letter.isNumber
      else { return nil }
      key = character
    }
    self.init(key, event.modifierFlags)
  }

  var isStandardEdit: Bool {
    modifiers == .command && ["c", "v"].contains(key)
  }

  var allowed: Bool {
    if isStandardEdit || (modifiers == .command && ["q", "w", "r", "o", " "].contains(key)) {
      return false
    }
    if modifiers.isEmpty && key.first?.isNumber == true { return false }
    if modifiers == [.option, .shift] {
      let global = defaults.integer(forKey: "hot")
      if HotKey.keys.indices.contains(global),
        HotKey.keys[global] == (key == " " ? "Space" : key.uppercased())
      {
        return false
      }
    }
    return true
  }

  var display: String {
    var name = ""
    if modifiers.contains(.control) { name += "⌃" }
    if modifiers.contains(.option) { name += "⌥" }
    if modifiers.contains(.shift) { name += "⇧" }
    if modifiers.contains(.command) { name += "⌘" }
    return name + (key == " " ? L("Space") : key == "\r" ? "↩" : key.uppercased())
  }
}

struct FileBindings {
  static let preference = "fileShortcuts"
  private struct Binding: Codable {
    var shortcut: FileShortcut
    var enabled: Bool
  }
  private var custom: [String: Binding]
  init() {
    custom =
      (defaults.data(forKey: Self.preference).flatMap {
        try? JSONDecoder().decode([String: Binding].self, from: $0)
      }) ?? [:]
    // Older builds could persist ⌘C / ⌘V, even when toggling a default off.
    // Retire those bindings without stealing another key the user customized.
    for (name, binding) in custom where binding.shortcut.isStandardEdit {
      guard let command = FileCommand(rawValue: name) else { continue }
      custom[name] = Binding(shortcut: command.standard, enabled: false)
    }
  }
  func shortcut(_ command: FileCommand) -> FileShortcut {
    custom[command.rawValue]?.shortcut ?? command.standard
  }
  func enabled(_ command: FileCommand) -> Bool {
    custom[command.rawValue]?.enabled ?? command.enabledByDefault
  }
  func action(for key: FileShortcut) -> FileCommand? {
    FileCommand.allCases.first { enabled($0) && shortcut($0) == key }
  }
  func action(for event: NSEvent) -> FileCommand? {
    FileShortcut(event).flatMap { action(for: $0) }
  }

  mutating func set(_ command: FileCommand, shortcut: FileShortcut, enabled: Bool) -> Bool {
    if enabled {
      guard shortcut.allowed else { return false }
      if let taken = action(for: shortcut), taken != command { return false }
    }
    custom[command.rawValue] = Binding(shortcut: shortcut, enabled: enabled)
    defaults.set(try? JSONEncoder().encode(custom), forKey: Self.preference)
    return true
  }
  mutating func reset() {
    custom.removeAll()
    defaults.removeObject(forKey: Self.preference)
  }
}

private struct MenuTarget {
  let session: String
  let file: File?
}

extension App {
  var fileActionHelp: String {
    let commands: [FileCommand] = [.preview, .finder]
    return commands.filter { bindings.enabled($0) }.map {
      bindings.shortcut($0).display + " " + $0.title
    }.joined(separator: " · ")
  }

  func performFileCommand(_ command: FileCommand) {
    switch command {
    case .preview: peek()
    case .finder: finder()
    case .copyPath: copyPath()
    case .paste: pasteImage()
    case .compare: compare()
    }
  }

  @objc func showActions(_ sender: NSButton) {
    let menu = fileMenu(for: selectedFile)
    menu.popUp(
      positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.height : 0),
      in: sender)
  }

  func fileMenu(for file: File?) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let binding = MenuTarget(session: session, file: file)
    @discardableResult
    func add(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      item.target = self
      item.representedObject = binding
      return item
    }
    func command(_ action: FileCommand, enabled: Bool = true) {
      let item = add(action.title, action.symbol, #selector(runFileAction(_:)))
      item.tag = FileCommand.allCases.firstIndex(of: action)!
      item.isEnabled = enabled
      if bindings.enabled(action) {
        let shortcut = bindings.shortcut(action)
        item.keyEquivalent = shortcut.key
        item.keyEquivalentModifierMask = shortcut.modifiers
      }
      if action == .paste {
        item.toolTip = L("Creates a temporary PNG kept for at least 24 hours.")
      }
    }
    if !current.isEmpty {
      command(.preview, enabled: file != nil)
      command(.finder, enabled: file != nil)
      command(.copyPath, enabled: file != nil)
      if file?.temporary == true {
        add(L("Save Copy…"), "square.and.arrow.down", #selector(saveMenuCopy(_:)))
        add(L("Remove from List"), "minus.circle", #selector(removeMenuPaste(_:)))
      } else if let candidate = current.first(where: { $0.file == file }),
        candidate.pick.conflictGroup != nil
      {
        command(.compare)
      } else if file == nil && pair != nil {
        command(.compare)
      }
      menu.addItem(.separator())
    }
    command(.paste)
    let folder = add(L("Add Folder…"), "folder.badge.plus", #selector(addFolder))
    folder.keyEquivalent = "o"
    folder.keyEquivalentModifierMask = [.command]
    menu.addItem(.separator())
    add(L("Keyboard Shortcuts…"), "keyboard", #selector(openShortcuts))
    return menu
  }

  // A menu may stay open while the index changes. Never act on the new
  // occupant of the old row, or on a different version of a pasted image.
  private func selectMenuFile(_ item: NSMenuItem) -> Bool {
    guard let binding = item.representedObject as? MenuTarget,
      session == binding.session, !dragging, panel.attachedSheet == nil
    else { return false }
    guard let file = binding.file else { return selectedFile == nil }
    guard let i = current.firstIndex(where: { $0.file == file }) else { return false }
    if i != selected { select(i) }
    return selectedFile == file
  }
  @objc private func runFileAction(_ item: NSMenuItem) {
    guard FileCommand.allCases.indices.contains(item.tag) else { return }
    let action = FileCommand.allCases[item.tag]
    guard let binding = item.representedObject as? MenuTarget, binding.session == session,
      action == .paste || selectMenuFile(item)
    else { return }
    performFileCommand(action)
  }
  @objc private func saveMenuCopy(_ item: NSMenuItem) {
    if selectMenuFile(item) { saveCopy() }
  }
  @objc private func removeMenuPaste(_ item: NSMenuItem) {
    if selectMenuFile(item) { removePaste() }
  }
}
