import AppKit

/// One window for the offer and the whole transfer. Automatic offers never
/// activate QuickAttach or take the user's keyboard focus.
final class UpdatePanel: NSObject {
  let window = Palette(
    contentRect: NSRect(x: 0, y: 0, width: 414, height: 220),
    styleMask: [.borderless], backing: .buffered, defer: true)
  private let view = Glass()
  private let heading = label("", 17, .semibold)
  private let detail = label("", 13, .regular, .secondaryLabelColor)
  private let metadata = label("", 12, .regular, .secondaryLabelColor)
  private let icon = NSImageView()
  private let meter = NSProgressIndicator()
  private let percent = label("", 12, .medium, .secondaryLabelColor)
  private let dismissButton = NSButton()
  private let primary = NSButton()
  private let skipButton = NSButton()
  var dismiss: (() -> Void)?
  var accept: (() -> Void)?
  var skip: (() -> Void)?
  var releases: (() -> Void)?

  override init() {
    super.init()
    window.contentView = view
    window.title = L("QuickAttach Update")
    window.colorSpace = .sRGB
    window.backgroundColor = .clear
    window.isOpaque = false
    window.hasShadow = true
    window.isReleasedWhenClosed = false
    window.hidesOnDeactivate = false
    window.center()
    window.keyHandler = { [weak self] event in
      if event.keyCode == 53
        || (event.modifierFlags.contains(.command)
          && event.charactersIgnoringModifiers == "w")
      {
        self?.cancel()
        return true
      }
      return false
    }
    view.wantsLayer = true
    view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    view.layer?.cornerRadius = 20
    view.layer?.masksToBounds = true
    view.place(icon, 22, 22, 30, 30)
    icon.symbolConfiguration = .init(pointSize: 21, weight: .medium)
    view.place(heading, 61, 26, 332, 22)
    detail.maximumNumberOfLines = 3
    detail.lineBreakMode = .byWordWrapping
    view.place(detail, 24, 66, 366, 56)
    view.place(metadata, 24, 124, 366, 19)
    meter.style = .bar
    meter.maxValue = 100
    view.place(meter, 26, 125, 310, 16)
    percent.alignment = .right
    percent.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    view.place(percent, 339, 125, 51, 16)
    for button in [primary, dismissButton, skipButton] {
      button.target = self
      button.bezelStyle = .rounded
      button.controlSize = .large
    }
    primary.action = #selector(install)
    primary.bezelColor = .controlAccentColor
    dismissButton.action = #selector(cancel)
    skipButton.action = #selector(ignore)
    skipButton.title = L("Skip Version")
    skipButton.isBordered = false
    skipButton.contentTintColor = .secondaryLabelColor
    skipButton.font = .systemFont(ofSize: 12)
    view.place(skipButton, 20, 163, 98, 30)
    view.addSubview(primary)
    view.addSubview(dismissButton)
  }
  @objc private func cancel() { if !dismissButton.isHidden { dismiss?() } }
  @objc private func install() { if let releases { releases() } else { accept?() } }
  @objc private func ignore() { skip?() }

  func show(
    _ title: String, _ text: String, symbol: String = "arrow.down.circle",
    versionInfo: String? = nil,
    action: String? = nil, cancel: String? = nil, canSkip: Bool = false,
    progress: Bool = false, manual: Bool = true
  ) {
    releases = nil
    heading.stringValue = title
    detail.stringValue = text
    detail.textColor = versionInfo == nil ? .secondaryLabelColor : .labelColor
    metadata.stringValue = versionInfo ?? ""
    metadata.isHidden = versionInfo == nil
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    icon.contentTintColor = symbol == "exclamationmark.triangle" ? .systemOrange : .systemTeal
    skipButton.isHidden = !canSkip
    var edge: CGFloat = 388
    for (button, text) in [(primary, action), (dismissButton, cancel)] {
      button.isHidden = text == nil
      guard let text else { continue }
      button.title = text
      button.sizeToFit()
      let w = max(86, button.frame.width + 8)
      button.frame = NSRect(x: edge - w, y: 158, width: w, height: 40)
      edge -= w + 8
    }
    meter.isHidden = !progress
    percent.isHidden = !progress
    if progress { advance(0) }
    #if !QA_PREVIEW
      if manual {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
      } else if !window.isVisible {
        window.orderFrontRegardless()
      }
    #else
      if !metadata.isHidden {
        precondition(meter.isHidden && !metadata.frame.intersects(detail.frame))
        precondition(metadata.fittingSize.width <= metadata.frame.width)
      }
      if !primary.isHidden && !dismissButton.isHidden {
        precondition(!primary.frame.intersects(dismissButton.frame))
        precondition(skipButton.isHidden || !skipButton.frame.intersects(dismissButton.frame))
      }
    #endif
  }
  func downloading(_ version: String) {
    show(
      L("Downloading QuickAttach %@…", version),
      L("QuickAttach will restart once the download is verified."),
      cancel: L("Cancel"), progress: true)
  }
  func advance(_ value: Int) {
    meter.isIndeterminate = false
    meter.doubleValue = Double(value)
    percent.stringValue = "\(value)%"
  }
}
