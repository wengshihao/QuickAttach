import ApplicationServices
import Foundation
import Shared

/// Only the file area of a standard open panel. The sidebar, preview,
/// path editor and browser document never participate in matching.
struct PickerPane {
  enum Kind: String {
    case list = "ListView"
    case icons = "IconView"
    case columns = "ColumnView"

    init?(role: String, identifier: String) {
      guard let kind = Self(rawValue: identifier) else { return nil }
      switch (kind, role) {
      case (.list, "AXOutline"), (.list, "AXTable"), (.icons, "AXList"), (.icons, "AXGrid"),
        (.columns, "AXBrowser"):
        self = kind
      default: return nil
      }
    }
  }

  let kind: Kind
  let container: AXUIElement

  static func locate(_ controls: [(element: AXUIElement, role: String)]) -> PickerPane? {
    let views = controls.compactMap { node -> (Kind, AXUIElement)? in
      guard ["AXOutline", "AXTable", "AXList", "AXGrid", "AXBrowser"].contains(node.role),
        let kind = Kind(role: node.role, identifier: AX.id(node.element))
      else { return nil }
      return (kind, node.element)
    }
    guard views.count == 1, let (kind, view) = views.first else { return nil }
    if kind != .columns { return PickerPane(kind: kind, container: view) }

    // Each ancestor has its own selected folder. Only the last file column
    // counts. A selection can add a preview to its right with no direct list.
    let columns = AX.many(view, "AXColumns", 128)
    for column in columns.reversed() {
      if AX.role(column) == "AXList" { return PickerPane(kind: kind, container: column) }
      guard AX.role(column) == "AXScrollArea" else { continue }
      let lists = AX.many(column, "AXChildren", 8).filter { AX.role($0) == "AXList" }
      if lists.count > 1 { return nil }
      if let list = lists.first { return PickerPane(kind: kind, container: list) }
    }
    return nil
  }

  func same(_ other: PickerPane) -> Bool {
    kind == other.kind && CFEqual(container, other.container)
  }

  private var selectionKey: String { kind == .list ? "AXSelectedRows" : "AXSelectedChildren" }

  var selection: [AXUIElement]? {
    // A failed read must not be mistaken for an empty selection.
    var count: CFIndex = 0
    let status = AXUIElementGetAttributeValueCount(container, selectionKey as CFString, &count)
    guard status == .success else { return AX.value(container, selectionKey) as? [AXUIElement] }
    if count == 0 { return [] }
    let selected = AX.many(container, selectionKey, 2)
    return selected.count == min(2, count) ? selected : nil
  }

  func items(_ limit: Int, start: Int = 0, visible: Bool = false) -> [AXUIElement] {
    if kind == .list {
      return AX.many(container, visible ? "AXVisibleRows" : "AXRows", limit, start: start)
    }
    if kind == .columns {
      return AX.many(container, visible ? "AXVisibleChildren" : "AXChildren", limit, start: start)
    }

    // Icon view has one section per group, even when grouping is off.
    // Selection belongs to the outer collection, not to a section or image.
    let key = visible ? "AXVisibleChildren" : "AXChildren"
    let sections = AX.many(container, "AXChildren", 128)
    if let first = sections.first, AX.role(first) == "AXGroup" {
      return AX.many(container, key, limit, start: start)
    }
    var result = [AXUIElement]()
    var skip = start
    for section in sections where AX.role(section) == "AXList" {
      var count: CFIndex = 0
      guard AXUIElementGetAttributeValueCount(section, key as CFString, &count) == .success
      else { return result }
      if skip >= count {
        skip -= count
        continue
      }
      // AXVisibleChildren can contain temporary wrappers during icon layout.
      // Resolve the first visible index back into the canonical AXChildren.
      var index = skip
      if visible {
        guard let first = AX.many(section, key, 1, start: skip).first,
          let offset = AX.value(first, "AXIndex") as? Int, offset >= 0
        else { return items(limit, start: start) }
        index = offset
      }
      // AppKit can return just 20 icons at a time. Advance by the actual
      // count within a section before crossing into the next one.
      var remaining = min(count - skip, limit - result.count)
      while remaining > 0 {
        let page = AX.many(section, "AXChildren", remaining, start: index)
        guard !page.isEmpty else { return result }
        result += page
        index += page.count
        remaining -= page.count
      }
      skip = 0
      if result.count >= limit { break }
    }
    return result
  }

  func visibleItems(_ limit: Int) -> [AXUIElement] {
    let shown = items(limit, visible: true)
    return shown.isEmpty ? items(limit) : shown
  }

  // A missing attribute or a transient read failure says nothing about
  // accept filters. Only an explicit denial on this file can hide a row.
  func explicitlyDisables(_ row: AXUIElement, file: File) -> Bool {
    if AX.value(row, "AXEnabled") as? Bool == false { return true }
    // Some open panels put the file filter on the name cell or its field
    // even though the row is exposed as selectable.
    for cell in AX.many(row, "AXChildren", 5) {
      let parts = kind == .list ? [cell] + AX.many(cell, "AXChildren", 5) : [cell]
      guard let item = parts.first(where: { AX.url($0)?.path == file.url.path }) else { continue }
      if AX.value(cell, "AXEnabled") as? Bool == false
        || AX.value(item, "AXEnabled") as? Bool == false { return true }
    }
    return false
  }

  // Only selection attributes are ever written on candidate files. Some
  // column views report an AX error even when the selection took effect.
  // Never submit a second write. Require a fresh, exact readback instead.
  func select(_ item: AXUIElement, valid: () -> Bool) -> Bool {
    guard let selected = selection, selected.count < 2 else { return false }
    if AX.canSet(container, selectionKey) {
      guard valid() else { return false }
      _ = AXUIElementSetAttributeValue(container, selectionKey as CFString, [item] as CFArray)
      return true
    }
    guard kind == .list, AX.canSet(item, "AXSelected"), valid() else { return false }
    _ = AXUIElementSetAttributeValue(item, "AXSelected" as CFString, kCFBooleanTrue)
    return true
  }

  private var scrollArea: AXUIElement? {
    guard let area = AX.one(container, "AXParent"), AX.role(area) == "AXScrollArea" else {
      return nil
    }
    return area
  }

  func isRevealed(_ item: AXUIElement) -> Bool {
    guard let area = scrollArea, let clip = AX.rect(area), !clip.isEmpty,
      let frame = AX.rect(item), !frame.isEmpty
    else { return false }
    var top = clip.minY
    if kind == .list, let header = AX.one(container, "AXHeader").flatMap(AX.rect),
      header.intersects(clip), header.maxY < clip.maxY
    {
      top = header.maxY
    }
    // Column groups can extend one point into the scroll view's border.
    return frame.minY >= top - 1 && frame.maxY <= clip.maxY + 1
  }

  // The native outline exposes scrolling as a writable attribute on the
  // filename cell, not necessarily an action on the selected row.
  func reveal(_ item: AXUIElement, valid: () -> Bool) {
    let scroll = "AXScrollToVisible"
    let cell = kind == .list ? AX.many(item, "AXChildren", 1).first : nil
    for part in [item, cell].compactMap({ $0 }) {
      if AX.canSet(part, scroll), valid(),
        AXUIElementSetAttributeValue(part, scroll as CFString, kCFBooleanTrue) == .success
      {
        return
      }
      if AX.actions(part).contains(scroll), valid(),
        AXUIElementPerformAction(part, scroll as CFString) == .success
      {
        return
      }
    }
    _ = scrollToItem(item, valid: valid)
  }

  // Virtualized icons do not publish a URL until they enter the viewport.
  // Adjust only this file area's vertical scrollbar, never the sidebar or
  // the horizontal column browser. Scrolling does not select anything.
  func scrollToItem(_ item: AXUIElement, valid: () -> Bool) -> Bool {
    guard let area = scrollArea, let frame = AX.rect(item), !frame.isEmpty,
      let clip = AX.rect(area), !clip.isEmpty,
      let content = AX.rect(container), content.height > clip.height,
      let bar = AX.one(area, "AXVerticalScrollBar"), AX.role(bar) == "AXScrollBar",
      AX.canSet(bar, "AXValue")
    else { return false }
    let fraction = (frame.midY - content.minY - clip.height / 2) / (content.height - clip.height)
    guard fraction.isFinite, valid() else { return false }
    return AXUIElementSetAttributeValue(
      bar, "AXValue" as CFString, NSNumber(value: min(1, max(0, fraction)))) == .success
  }

  func verified(_ file: File) -> AXUIElement? {
    guard let selected = selection, selected.count == 1, let row = selected.first,
      let url = AX.rowURL(row), PickerRules.matches(url, file: file), file.valid()
    else { return nil }
    if kind == .list { return (AX.value(row, "AXSelected") as? Bool) == true ? row : nil }
    // Icon and column views select an AXGroup but expose the file URL and
    // the selected bit on the contained image or name field.
    let selectedFile = ([row] + AX.many(row, "AXChildren", 5)).contains { part in
      AX.url(part)?.path == url.path && AX.value(part, "AXSelected") as? Bool == true
    }
    return selectedFile ? row : nil
  }
}
