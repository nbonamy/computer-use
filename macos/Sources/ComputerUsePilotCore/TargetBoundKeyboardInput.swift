import Darwin
import Foundation

enum TargetBoundKeyboardInputError: Error, Equatable {
  case targetLostFocus
}

struct TargetBoundKeyboardInput {
  let isTargetFocused: (pid_t) -> Bool
  let pauseBetweenCharacters: (useconds_t) -> Void
  let postCharacter: (Character) -> Void

  func post(_ text: String, targetPID: pid_t) throws {
    for (index, character) in text.enumerated() {
      guard isTargetFocused(targetPID) else {
        throw TargetBoundKeyboardInputError.targetLostFocus
      }
      postCharacter(character)
      // Give focus changes from first input or a navigation key time to propagate.
      let mayMoveFocus = index == 0 || character == "\t" || character == "\n" || character == "\r"
      pauseBetweenCharacters(mayMoveFocus ? 5_000 : 2_000)
    }
  }
}
