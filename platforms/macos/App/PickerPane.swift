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
      if skip > 0 {
        var count: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(section, key as CFString, &count) == .success
        else { return result }
        if skip >= count {
          skip -= count
          continue
        }
      }
      let page = AX.many(section, key, limit - result.count, start: skip)
      if visible, let first = page.first {
        // Prefer the canonical group objects from AXChildren. AXVisibleChildren
        // can contain temporary wrappers during icon layout.
        guard let index = AX.value(first, "AXIndex") as? Int, index >= 0 else {
          return items(limit, start: start)
        }
        result += AX.many(section, "AXChildren", page.count, start: index)
      } else {
        result += page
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
