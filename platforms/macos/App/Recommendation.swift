import AppKit
import Shared

// Native button tracking and VoiceOver, with one small drawing pass per row.
// Drawing text separately keeps both the source and file extension visible.
final class SelectButton: NSButton, NSMenuDelegate {
  enum Inspection { case preview, reveal }
  var inspect: ((SelectButton, Inspection) -> Void)?
  private(set) var trackingMenu = false
  private var face: FileFace?
  private var hovering = false
  var feedback = FileFace.State.idle {
    didSet {
      guard oldValue != feedback else { return }
      setAccessibilitySelected(feedback == .verified)
      needsDisplay = true
    }
  }
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
        owner: self))
  }
  override func mouseEntered(with event: NSEvent) {
    hovering = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovering = false
    needsDisplay = true
  }

  override func rightMouseDown(with event: NSEvent) {
    guard let menu = menu(for: event) else { return }
    NSMenu.popUpContextMenu(menu, with: event, for: self)
  }
  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) {
      rightMouseDown(with: event)
    } else {
      super.mouseDown(with: event)
    }
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    guard isEnabled, inspect != nil else { return nil }
    let actions = NSMenu()
    actions.delegate = self
    for (title, symbol, selector) in [
      (L("Preview"), "eye", #selector(previewFile)),
      (L("Show in Finder"), "folder", #selector(revealFile)),
    ] {
      let item = actions.addItem(withTitle: title, action: selector, keyEquivalent: "")
      item.target = self
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    return actions
  }
  func menuWillOpen(_ menu: NSMenu) {
    trackingMenu = true
    needsDisplay = true
  }
  func menuDidClose(_ menu: NSMenu) {
    trackingMenu = false
    needsDisplay = true
  }
  @objc private func previewFile() { inspect?(self, .preview) }
  @objc private func revealFile() { inspect?(self, .reveal) }

  func configure(_ row: Candidate, among rows: [Candidate]) {
    let file = row.file
    let content = FileFace(row, folder: pathLabel(file, among: rows))
    face = content
    isBordered = false
    setButtonType(.momentaryChange)
    setAccessibilityLabel(L("Select %@, %@, %@", file.name, content.detail, content.size))
    let help =
      L("Selects the file. You confirm the final choice.") + "\n"
      + L("Right-click a file to preview it or show it in Finder.")
    setAccessibilityHelp(help)
    toolTip = [
      file.url.path, content.detail + " · " + content.size,
      help,
    ].joined(separator: "\n")
  }

  override func draw(_ dirtyRect: NSRect) {
    face?.draw(
      in: bounds, state: feedback, hover: isEnabled && (hovering || trackingMenu),
      pressed: isHighlighted)
  }
}
