import Carbon
import CoreGraphics
import Foundation

enum KeyboardLayout {
  struct Key: Equatable {
    let keyCode: CGKeyCode
    let flags: CGEventFlags
  }

  static func findKey(for symbol: String, translate: (CGKeyCode, CGEventFlags) -> String?) -> Key? {
    let keypad: Set<CGKeyCode> = [65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
    // A shifted top-row digit (AZERTY) is preferable to an unmodified keypad
    // digit: browser consumers distinguish Digit9 from Numpad9.
    for keypadOnly in [false, true] {
      for flags: CGEventFlags in [[], .maskShift, .maskAlternate, [.maskShift, .maskAlternate]] {
        for code: CGKeyCode in 0..<128 where keypad.contains(code) == keypadOnly && translate(code, flags) == symbol {
          return Key(keyCode: code, flags: flags)
        }
      }
    }
    return nil
  }

  /// TIS is main-thread-only. Unsupported layouts and characters retain the
  /// caller's Unicode path, without pretending they are a US hardware key.
  static func resolve(_ symbol: String) -> Key? {
    guard Thread.isMainThread,
      let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
    defer { withExtendedLifetime(data) {} }
    guard CFDataGetLength(data) > 0, let bytes = CFDataGetBytePtr(data) else { return nil }
    let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
    let keyboardType = UInt32(LMGetKbdType())
    return findKey(for: symbol) { code, flags in
      var deadState: UInt32 = 0
      var length = 0
      var units = [UniChar](repeating: 0, count: 8)
      let modifiers: UInt32 = (flags.contains(.maskShift) ? UInt32(shiftKey) : 0)
        | (flags.contains(.maskAlternate) ? UInt32(optionKey) : 0)
      let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifiers >> 8,
        keyboardType, 0, &deadState, units.count, &length, &units)
      guard status == noErr, deadState == 0, length > 0, length <= units.count else { return nil }
      return String(decoding: units.prefix(length), as: UTF16.self)
    }
  }
}
