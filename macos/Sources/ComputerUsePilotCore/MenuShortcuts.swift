import ApplicationServices
import Foundation

struct MenuShortcut: Hashable, Sendable {
  enum Scope: String { case off, direct, all }

  let menu: String
  let title: String
  let chord: String

  // A shortcut alone doesn't identify its command. Keep remaps, other menus
  // and localized labels we can't verify.
  private static let standardEdit = ["Copy": "⌘C", "Paste": "⌘V", "Cut": "⌘X",
    "Select All": "⌘A", "Undo": "⌘Z", "Redo": "⇧⌘Z", "Paste and Match Style": "⌥⇧⌘V"]

  struct Node {
    let role: String
    var title = ""
    var enabled: Bool?
    var character = ""
    var modifiers: Int?
    var virtualKey: Int?
    var glyph: Int?
    var children: [AXUIElement] = []

    // Menu Manager glyphs and hardware codes for non-printing keys only.
    private static let glyphs = [2: "⇥", 9: "Space", 10: "⌦", 11: "↩", 23: "⌫", 27: "⎋",
      98: "⇞", 100: "←", 101: "→", 104: "↑", 106: "↓", 107: "⇟"]
    private static let keys = [36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 115: "↖", 116: "⇞",
      117: "⌦", 119: "↘", 121: "⇟", 123: "←", 124: "→", 125: "↓", 126: "↑"]

    private var key: String? {
      if let glyph, let symbol = Self.glyphs[glyph] { return symbol }
      if let glyph, (111...122).contains(glyph) { return "F\(glyph - 110)" }
      if character == " " { return "Space" }
      if character.count == 1, character.unicodeScalars.allSatisfy({ !$0.properties.isWhitespace &&
        $0.properties.generalCategory != .control && $0.properties.generalCategory != .privateUse }) {
        return character.uppercased()
      }
      return virtualKey.flatMap { Self.keys[$0] }
    }

    func shortcut(menu: String, appName: String? = nil) -> MenuShortcut? {
      guard role == kAXMenuItemRole, enabled == true, !title.isEmpty, !menu.isEmpty,
        let flags = modifiers, (0...15).contains(flags), let key else { return nil }
      // AXMenuItemModifiers uses an inverted Command bit.
      let chord = (flags & 4 != 0 ? "⌃" : "") + (flags & 2 != 0 ? "⌥" : "") +
        (flags & 1 != 0 ? "⇧" : "") + (flags & 8 == 0 ? "⌘" : "") + key
      if menu == "Edit", standardEdit[title] == chord { return nil }
      if menu == "File", chord == "⌘P", ["Print", "Print…", "Print..."].contains(title) { return nil }
      if menu == "Window", title == "Minimize", chord == "⌘M" { return nil }
      if let appName, menu == appName {
        if chord == "⌘H", title == "Hide \(appName)" { return nil }
        if chord == "⌥⌘H", title == "Hide Others" { return nil }
        if chord == "⌘Q", title == "Quit \(appName)" { return nil }
      }
      // System logout titles include the current user's name.
      if menu == "Apple", title.hasPrefix("Log Out "), ["⇧⌘Q", "⌥⇧⌘Q"].contains(chord) { return nil }
      return MenuShortcut(menu: menu, title: title, chord: chord)
    }
  }

  private static let fields = [kAXRoleAttribute, kAXTitleAttribute, kAXEnabledAttribute,
    kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXMenuItemCmdVirtualKeyAttribute,
    kAXMenuItemCmdGlyphAttribute, kAXChildrenAttribute]

  // One AX call per node. No menu press or focus request.
  static func read(_ element: AXUIElement) -> Node? {
    var result: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(element, fields as CFArray, [], &result) == .success,
      let values = result as? [CFTypeRef], values.count == fields.count,
      let role = values[0] as? String else { return nil }
    let title = (values[1] as? String ?? "").split(whereSeparator: { $0.isNewline }).joined(separator: " ")
    return Node(role: role, title: title, enabled: values[2] as? Bool, character: values[3] as? String ?? "",
      modifiers: values[4] as? Int, virtualKey: values[5] as? Int, glyph: values[6] as? Int,
      children: values[7] as? [AXUIElement] ?? [])
  }

  static func scan(_ bar: AXUIElement, scope: Scope, appName: String? = nil,
    readNode: (AXUIElement) -> Node? = read) -> [MenuShortcut]? {
    guard scope != .off else { return nil }
    var seen = Set<AXUIElement>()
    var found = Set<MenuShortcut>()
    var shortcuts = [MenuShortcut]()
    var pending = [(bar, "")]
    while let (element, menu) = pending.popLast() {
      guard seen.insert(element).inserted else { continue }
      guard let node = readNode(element) else { return nil }
      guard node.enabled != false else { continue }
      if let shortcut = node.shortcut(menu: menu, appName: appName), found.insert(shortcut).inserted {
        shortcuts.append(shortcut)
      }
      if node.role == kAXMenuItemRole, scope == .direct { continue }
      var path = menu
      if [kAXMenuBarItemRole, kAXMenuItemRole].contains(node.role), !node.title.isEmpty {
        path = menu.isEmpty ? node.title : menu + " › " + node.title
      }
      for child in node.children.reversed() { pending.append((child, path)) }
    }
    return shortcuts
  }

  static func lines(_ items: [MenuShortcut], prefix: String = "") -> [String] {
    var menus = [String]()
    var groups = [String: [String]]()
    for item in items {
      if groups[item.menu] == nil { menus.append(item.menu) }
      groups[item.menu, default: []].append(item.chord + " " + item.title)
    }
    return menus.map { prefix + $0 + ": " + groups[$0]!.joined(separator: " · ") }
  }
}
