import AppKit
import QuickLookUI
import Shared

/// The window owns a single Quick Look session. An index update is never a
/// request to close it. In particular, a save can race the original click.
final class FilePreview {
  private weak var owner: App?
  private weak var window: NSWindow?
  private var view: QLPreviewView?
  private var checking: DispatchWorkItem?
  private var revision = 0
  private var needsRecheck = false
  private(set) var file: File
  let isSuggestion: Bool

  init(owner: App, window: NSWindow, file: File, isSuggestion: Bool) {
    self.owner = owner
    self.window = window
    self.file = file
    self.isSuggestion = isSuggestion
    load(file)
  }

  private func load(_ next: File) {
    guard let content = window?.contentView else { return }
    file = next
    if let view {
      view.refreshPreviewItem()
      return
    }
    content.reset()
    guard let quick = QLPreviewView(frame: content.bounds, style: .normal) else {
      unavailable(updated: false)
      return
    }
    quick.shouldCloseWithWindow = false
    quick.autoresizingMask = [.width, .height]
    content.addSubview(quick)
    view = quick
    quick.previewItem = next.url as NSURL
  }

  func reconcile() {
    guard let owner else { return }
    guard checking == nil else {
      needsRecheck = true
      return
    }
    let original = file
    guard PickerRules.eligible(original, grants: owner.grants) else {
      unavailable(updated: false)
      return
    }
    if view != nil && original.valid() { return }
    let version = revision
    // A file provider can briefly withdraw a file as it writes. Give the
    // write time to finish, without blocking the main thread or closing QL.
    let task = DispatchWorkItem { [weak self] in
      let stable = PickerRules.stableVersion(of: original, valid: { true })
      DispatchQueue.main.async { [weak self] in
        guard let self, self.revision == version, let app = self.owner,
          app.quickLook === self
        else { return }
        self.checking = nil
        if self.needsRecheck {
          self.needsRecheck = false
          if stable?.valid() != true {
            self.reconcile()
            return
          }
        }
        if let stable, PickerRules.eligible(stable, grants: app.grants), stable.valid() {
          if self.view == nil || !original.stamp.sameContentStamp(as: stable.stamp) {
            self.load(stable)
          } else {
            self.file = stable
          }
        } else {
          self.unavailable(updated: self.replacement != nil)
        }
      }
    }
    checking = task
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.18, execute: task)
  }

  // An atomic replacement is a different file. Require an explicit click
  // before loading it, even if another item has exactly the same name.
  private var replacement: File? {
    guard let owner, !file.temporary, PickerRules.eligible(file, grants: owner.grants),
      file.source.valid, let next = File(source: file.source, url: file.url),
      next.id != file.id, next.valid()
    else { return nil }
    return next
  }

  @objc private func showUpdated() {
    guard let next = replacement else {
      reconcile()
      return
    }
    revision += 1
    checking?.cancel()
    checking = nil
    needsRecheck = false
    load(next)
  }

  private func unavailable(updated: Bool) {
    guard let content = window?.contentView else { return }
    view?.close()
    view = nil
    content.reset()
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 14
    let symbol = NSImageView()
    symbol.image = NSImage(
      systemSymbolName: updated ? "doc.badge.clock" : "doc.questionmark",
      accessibilityDescription: nil)
    symbol.symbolConfiguration = .init(pointSize: 32, weight: .light)
    symbol.contentTintColor = .secondaryLabelColor
    stack.addArrangedSubview(symbol)
    stack.addArrangedSubview(
      label(updated ? L("This file has changed.") : L("Preview unavailable"), 16, .semibold))
    if updated {
      stack.addArrangedSubview(
        NSButton(title: L("Preview New Version"), target: self, action: #selector(showUpdated)))
    }
    stack.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
    ])
  }

  func finish() {
    revision += 1
    checking?.cancel()
    checking = nil
    view?.close()
    view = nil
  }
}
