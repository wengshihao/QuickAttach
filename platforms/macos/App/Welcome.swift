import AppKit

// Manual setup is also available after skipping or removing all sources.
private final class FolderButton: NSButton {
  private var inside = false { didSet { needsDisplay = true } }
  private var area: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let area { removeTrackingArea(area) }
    let next = NSTrackingArea(
      rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
      owner: self)
    area = next
    addTrackingArea(next)
  }
  override func mouseEntered(with event: NSEvent) { inside = true }
  override func mouseExited(with event: NSEvent) { inside = false }

  override func draw(_ dirtyRect: NSRect) {
    let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 13, yRadius: 13)
    let tint = NSColor.controlAccentColor
    (inside || isHighlighted ? tint : NSColor.labelColor)
      .withAlphaComponent(isHighlighted ? 0.18 : inside ? 0.10 : 0.045).setFill()
    path.fill()
    if inside || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
      tint.withAlphaComponent(0.65).setStroke()
      path.stroke()
    }
    // The default imageAbove cell hugs the top edge of tall buttons.
    if let image {
      let icon = image.withSymbolConfiguration(.init(paletteColors: [tint])) ?? image
      let rect = NSRect(
        x: (bounds.width - icon.size.width) / 2,
        y: 26 - icon.size.height / 2, width: icon.size.width, height: icon.size.height)
      icon.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
      )
    }
    let style: [NSAttributedString.Key: Any] = [
      .font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
    ]
    let size = (title as NSString).size(withAttributes: style)
    (title as NSString).draw(
      at: NSPoint(x: (bounds.width - size.width) / 2, y: 49), withAttributes: style)
  }
}

extension App {
  func emptyState() {
    if preparingFiles {
      let status = label(L("Finding files…"), 14, .medium, .secondaryLabelColor)
      status.alignment = .center
      glass.place(status, 20, 92, 370, 24)
      return
    }
    let first = grants.isEmpty
    let paused = !first && grants.allSatisfy { !$0.enabled }
    let shallow = errors.isEmpty && grants.contains { $0.enabled && !$0.includesSubfolders }
    let heading =
      first
      ? L("Choose your folders")
      : paused ? L("All folders are paused") : L("No suggestions yet")
    let detail =
      first
      ? L("Then drag files into chats or websites.")
      : paused
        ? L("Resume a folder in Settings to see its files.")
        : shallow
          ? L("Check Subfolders in Settings to include nested files.")
          : errors.isEmpty
            ? L("New files will appear here automatically.") : L("Check folder access")
    glass.place(label(heading, 19, .semibold), 20, 59, 370, 28)
    glass.place(label(detail, 13, .regular, .secondaryLabelColor), 20, 90, 370, 22)
    if first {
      for i in 0...2 {
        let preset = i == 2 ? nil : SourcePreset(rawValue: i)
        let name = preset?.title ?? L("Other Folder")
        let b = FolderButton(
          title: name, target: self,
          action: preset == nil ? #selector(addFolder) : #selector(addPreset(_:)))
        b.isBordered = false
        b.font = .systemFont(ofSize: 13, weight: .medium)
        b.image = NSImage(
          systemSymbolName: preset?.symbol ?? "folder.badge.plus", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 23, weight: .medium))
        b.contentTintColor = .controlAccentColor
        b.imagePosition = .imageAbove
        b.tag = i
        b.setAccessibilityLabel(name)
        b.toolTip = L("Choose a folder in the system dialog")
        glass.place(b, 18 + CGFloat(i) * 126, 123, 121, 82)
      }
      let setup = button(L("Set up automatic suggestions…"), self, #selector(preferences), "rectangle.on.rectangle")
      setup.imageHugsTitle = true
      glass.place(setup, 16, 214, 378, 30)
    } else {
      let manage = button(L("Manage Folders…"), self, #selector(preferences), "folder")
      manage.imageHugsTitle = true
      glass.place(manage, 15, 124, 178, 32)
    }
  }
}
