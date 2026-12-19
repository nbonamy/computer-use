import ApplicationServices
import XCTest
@testable import ComputerUsePilotCore

@MainActor
final class MenuShortcutsTests: XCTestCase {
  private let bar = AXUIElementCreateApplication(1)
  private let menu = AXUIElementCreateApplication(2)
  private let item = AXUIElementCreateApplication(3)
  private let leaf = AXUIElementCreateApplication(4)

  func testReadsCurrentMenuAndRequiresPositiveEnabledEvidence() {
    var enabled: Bool? = true
    var parentEnabled = true
    var label = "Déplacer"
    func inspect(_ scope: MenuShortcut.Scope = .all) -> [MenuShortcut]? {
      MenuShortcut.scan(bar, scope: scope) { node in
        if node == bar { return .init(role: "AXMenuBar", children: [self.menu]) }
        if node == self.menu { return .init(role: "AXMenuBarItem", title: "Fichier", children: [self.item]) }
        if node == self.item {
          return .init(role: "AXMenuItem", title: "Autres", enabled: parentEnabled, children: [self.leaf])
        }
        return .init(role: "AXMenuItem", title: label, enabled: enabled, character: "g", modifiers: 1)
      }
    }
    XCTAssertEqual(inspect(), [.init(menu: "Fichier › Autres", title: "Déplacer", chord: "⇧⌘G")])
    XCTAssertEqual(inspect(.direct), [])
    XCTAssertEqual(inspect(.off), nil)
    enabled = false
    XCTAssertEqual(inspect(), [])
    enabled = nil
    XCTAssertEqual(inspect(), [])
    enabled = true
    parentEnabled = false
    XCTAssertEqual(inspect(), [])
    parentEnabled = true
    label = "Nouveau"
    XCTAssertEqual(inspect()?.first?.title, "Nouveau")
  }

  func testOnlyKnownScopeOptionsAreAccepted() {
    for mode in ["off", "direct", "all"] {
      XCTAssertNoThrow(try PilotArguments.validate(command: "get_app_state", arguments: ["shortcutScope": .string(mode)]))
    }
    XCTAssertThrowsError(try PilotArguments.validate(command: "get_app_state", arguments: ["shortcutScope": .string("yes")]))
  }

  func testMenuDisappearanceAndCyclesDoNotInventChanges() {
    XCTAssertNil(MenuShortcut.scan(bar, scope: .all) { _ in nil })
    XCTAssertEqual(MenuShortcut.scan(bar, scope: .all) { _ in .init(role: "AXMenuBar", children: [self.bar]) }, [])
  }

  func testSuppressesOnlyExactStandardBindings() {
    func binding(_ title: String, _ key: String, _ modifiers: Int = 0, menu: String = "Edit") -> MenuShortcut? {
      MenuShortcut.Node(role: "AXMenuItem", title: title, enabled: true, character: key,
        modifiers: modifiers).shortcut(menu: menu)
    }
    for (title, key) in [("Copy","C"), ("Cut","X"), ("Paste","V"), ("Undo","Z"), ("Select All","A")] {
      XCTAssertNil(binding(title, key))
    }
    XCTAssertNil(binding("Redo", "Z", 1))
    for title in ["Print", "Print…", "Print..."] {
      XCTAssertNil(binding(title, "P", menu: "File"))
    }
    XCTAssertEqual(binding("Print…", "P", 1, menu: "File")?.chord, "⇧⌘P")
    XCTAssertNotNil(binding("Quick Open", "P", menu: "File"))
    XCTAssertNotNil(binding("Print", "P", menu: "Custom"))
    XCTAssertNil(binding("Log Out Example…", "Q", 1, menu: "Apple"))
    XCTAssertNotNil(binding("Log Out Example…", "Q", 1, menu: "Account"))
    XCTAssertEqual(binding("Copy", "C", 1)?.chord, "⇧⌘C")
    XCTAssertEqual(binding("Copy Link", "C")?.chord, "⌘C")
    XCTAssertNotNil(binding("Copy", "C", menu: "Custom"))
    XCTAssertEqual(binding("New", "N", 14)?.chord, "⌃⌥N")
    XCTAssertNil(binding("Unknown", "P", 16))
    XCTAssertNil(binding("No key", ""))
  }

  func testStandardCommandsRequireTheRightMenuTitleAndChord() {
    func inspect(_ menuTitle: String, _ title: String, _ key: String, _ flags: Int,
      appName: String? = "Example App") -> [MenuShortcut]? {
      MenuShortcut.scan(bar, scope: .direct, appName: appName) { node in
        if node == bar { return .init(role: "AXMenuBar", children: [self.menu]) }
        if node == self.menu { return .init(role: "AXMenuBarItem", title: menuTitle, children: [self.item]) }
        return .init(role: "AXMenuItem", title: title, enabled: true, character: key, modifiers: flags)
      }
    }
    for (menu, title, key, flags, custom) in [
      ("Example App", "Hide Example App", "H", 0, "Hide Sidebar"),
      ("Example App", "Hide Others", "H", 2, "Hide Other Tabs"),
      ("Example App", "Quit Example App", "Q", 0, "Quit Example App and Close All Windows"),
      ("Edit", "Paste and Match Style", "V", 3, "Paste as Plain Text"),
      ("Window", "Minimize", "M", 0, "Minimize All")
    ] {
      XCTAssertEqual(inspect(menu, title, key, flags), [], title)
      XCTAssertEqual(inspect(menu, title, key, flags | 4)?.first?.title, title)
      XCTAssertEqual(inspect(menu, custom, key, flags)?.first?.title, custom)
      XCTAssertEqual(inspect("Custom", title, key, flags)?.first?.title, title)
    }
    XCTAssertEqual(inspect("Other", "Quit Other", "Q", 0)?.first?.title, "Quit Other")
    XCTAssertEqual(inspect("Example App", "Hide Others", "H", 2, appName: nil)?.first?.title, "Hide Others")
  }

  func testSpecialKeysAndUnknownMetadata() {
    func key(_ code: Int?, _ glyph: Int?, _ flags: Int?) -> String? {
      MenuShortcut.Node(role: "AXMenuItem", title: "Go", enabled: true, modifiers: flags,
        virtualKey: code, glyph: glyph).shortcut(menu: "Go")?.chord
    }
    XCTAssertEqual(key(126, nil, 0), "⌘↑")
    XCTAssertEqual(key(nil, 0x17, 0), "⌘⌫")
    XCTAssertNil(key(0, nil, 0))
    XCTAssertNil(key(126, nil, nil))
  }

  func testShortcutDiffAndFullContextAreIndependentOfElementIDs() {
    let history = AccessibilityStateHistory()
    let new = MenuShortcut(menu: "File", title: "New", chord: "⌘N")
    let save = MenuShortcut(menu: "File", title: "Save", chord: "⌘S")
    func render(_ shortcuts: [MenuShortcut]?, force: Bool = false, limit: Int? = nil) -> AccessibilityStateRender {
      history.render(key: "app", header: [String(repeating: "context ", count: 60)], rows: [],
        footer: ["Focused"], disableDiff: force, maxTextCharacters: limit, shortcuts: shortcuts)
    }
    XCTAssertTrue(render([new]).text.hasSuffix("Shortcuts:\nFile: ⌘N New"))
    XCTAssertFalse(render([new]).text.contains("Shortcuts"))
    let change = render([save])
    XCTAssertEqual(change.kind, "diff")
    XCTAssertTrue(change.text.contains("- File: ⌘N New"))
    XCTAssertTrue(change.text.contains("+ File: ⌘S Save"))
    XCTAssertFalse(change.text.contains("no accessibility changes"))
    XCTAssertFalse(change.fullText.contains("⌘N"))
    XCTAssertTrue(change.fullText.contains("⌘S"))
    XCTAssertTrue(render([]).text.contains("- File: ⌘S Save"))
    XCTAssertTrue(render([new], force: true).text.contains("File: ⌘N New"))
    XCTAssertTrue(render(nil).text.contains("Shortcuts unavailable"))
    XCTAssertTrue(render([new]).text.contains("⌘N New"))
    XCTAssertFalse(render([new], force: true, limit: 495).fullText.contains("Shortcuts"))
    XCTAssertTrue(render([new]).text.contains("⌘N New"))
  }
}
