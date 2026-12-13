import AppKit
import CoreGraphics
import XCTest
@testable import ComputerUsePilotCore

final class KeyboardChordTests: XCTestCase {
  @MainActor
  func testDefaultResolverUsesTheCurrentLayoutOnTheHandlerThread() throws {
    let digit = try XCTUnwrap(KeyboardLayout.resolve("9"))
    let chord = try KeyboardChord.parse("9")
    XCTAssertEqual(chord.keyCode, digit.keyCode)
    XCTAssertEqual(chord.flags, digit.flags)
    XCTAssertEqual(try chord.events().map { $0.getIntegerValueField(.keyboardEventKeycode) },
                   [Int64(digit.keyCode), Int64(digit.keyCode)])
  }

  func testUnmodifiedDigitUsesItsLayoutKeyWithoutLosingLiteralText() throws {
    let chord = try KeyboardChord.parse("9", keyResolver: { _ in .init(keyCode: 25, flags: []) })
    XCTAssertEqual(chord.keyCode, 25)
    XCTAssertEqual(chord.text, "9")
    for event in try chord.events() {
      XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), 25)
      XCTAssertEqual(NSEvent(cgEvent: event)?.characters, "9")
      XCTAssertEqual(event.flags, [])
    }
  }

  func testLayoutRequiredShiftAndUnicodeFallbackPreserveTheRequestedCharacter() throws {
    let shifted = try KeyboardChord.parse("9", keyResolver: { _ in .init(keyCode: 25, flags: .maskShift) })
    XCTAssertEqual(shifted.flags, .maskShift)
    XCTAssertEqual(shifted.text, "9")
    let unicode = try KeyboardChord.parse("👩🏽‍💻", keyResolver: { _ in nil })
    XCTAssertNil(unicode.keyCode)
    XCTAssertEqual(unicode.text, "👩🏽‍💻")
    let events = try KeyboardChord(flags: .maskAlternate, keyCode: nil, text: "é").events()
    XCTAssertTrue(events.allSatisfy { $0.flags == .maskAlternate })
  }

  func testModifiedShortcutsKeepTheirExistingKeyAndModifierContract() throws {
    let chord = try KeyboardChord.parse("Super+Shift+g", keyResolver: { _ in XCTFail("Do not reinterpret existing modified shortcuts"); return nil })
    XCTAssertEqual(chord.keyCode, 5)
    XCTAssertEqual(chord.flags, [.maskCommand, .maskShift])
    XCTAssertNil(chord.text)
  }

  func testLayoutLookupMatchesSymbolsAtTheirActualPositionsAndModifiers() {
    let translate: (CGKeyCode, CGEventFlags) -> String? = { code, flags in
      if code == 92, flags.isEmpty { return "9" }
      if code == 25, flags == .maskShift { return "9" }
      if code == 0, flags.isEmpty { return "q" }
      return nil
    }
    XCTAssertEqual(KeyboardLayout.findKey(for: "9", translate: translate), .init(keyCode: 25, flags: .maskShift))
    XCTAssertEqual(KeyboardLayout.findKey(for: "q", translate: translate), .init(keyCode: 0, flags: []))
    XCTAssertNil(KeyboardLayout.findKey(for: "😀", translate: translate))
  }

  /// macOS 27 reads a background click's window-location stamp as a
  /// window-local, top-left point; earlier releases expected the screen point.
  func testBackgroundClickWindowLocationFollowsTheOSRelease() {
    let window = CGRect(x: 100, y: 33, width: 800, height: 600)
    let point = CGPoint(x: 257.5, y: 197.5)
    XCTAssertEqual(SyntheticAppFocus.windowLocation(of: point, inWindowBounds: window, osMajorVersion: 27),
      CGPoint(x: 157.5, y: 164.5))
    XCTAssertEqual(SyntheticAppFocus.windowLocation(of: point, inWindowBounds: window, osMajorVersion: 26), point)
  }

  /// A background Open/Save panel drops modified shortcuts; Go To opens from
  /// a typed "/", cleared so the caller types the full path as usual.
  func testGoToFolderBecomesSlashThenBackspaceForRemotePanels() throws {
    for spelling in ["Super+Shift+g", "cmd+shift+G", "Shift+Super_L+g"] {
      XCTAssertEqual(try KeyboardChord.parse(spelling).remotePanelEquivalent(),
        [KeyboardChord(flags: [], keyCode: nil, text: "/"), try KeyboardChord.parse("BackSpace")])
    }
    XCTAssertNil(try KeyboardChord.parse("Return").remotePanelEquivalent())
    XCTAssertNil(try KeyboardChord.parse("Super+g").remotePanelEquivalent())
  }

  func testShortcutEventsCarryKeyCodeAndModifiers() throws {
    let events = try KeyboardChord.parse("Super+Shift+g").events()
    XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp])
    for event in events {
      XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), 5)
      XCTAssertTrue(event.flags.contains(.maskCommand))
      XCTAssertTrue(event.flags.contains(.maskShift))
    }
    XCTAssertEqual(try KeyboardChord.parse("Shift+Super+g").events().map(\.flags), events.map(\.flags))
  }

  func testReturnAndLiteralTextRetainTheirCharacters() throws {
    for (key, text) in [("Return", "\r"), ("/", "/"), ("é", "é")] {
      let events = try KeyboardChord.parse(key).events()
      XCTAssertEqual(events.count, 2)
      XCTAssertEqual(NSEvent(cgEvent: events[0])?.characters, text)
    }
  }

  func testParsesAliasesAndWhitespace() throws {
    let chord = try KeyboardChord.parse(" Ctrl + Shift + a ")
    XCTAssertEqual(chord.keyCode, 0)
    XCTAssertTrue(chord.flags.contains(.maskControl))
    XCTAssertTrue(chord.flags.contains(.maskShift))
  }

  func testParsesNamedKeyAndLiteralUnicode() throws {
    XCTAssertEqual(try KeyboardChord.parse("Return").keyCode, 36)
    XCTAssertEqual(try KeyboardChord.parse("é").text, "é")
    XCTAssertEqual(try KeyboardChord.parse("A").text, "A")
  }

  func testRejectsUnknownModifier() {
    XCTAssertThrowsError(try KeyboardChord.parse("Hyper+a"))
  }
}
