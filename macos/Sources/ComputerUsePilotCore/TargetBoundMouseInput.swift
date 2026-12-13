import CoreGraphics
import Darwin

enum TargetBoundMouseInputError: Error, Equatable {
  case targetLostFocus
}

struct TargetBoundMouseInput {
  let isTargetFocused: (pid_t) -> Bool
  let currentPointerLocation: () -> CGPoint
  let postClicks: (CGPoint, Int, CGMouseButton) -> Void
  let movePointer: (CGPoint) -> Void
  var movementPause: () -> Void = { usleep(16_000) }

  func click(
    at point: CGPoint,
    clickCount: Int,
    button: CGMouseButton = .left,
    targetPID: pid_t
  ) throws {
    guard isTargetFocused(targetPID) else {
      throw TargetBoundMouseInputError.targetLostFocus
    }
    let pointerLocation = currentPointerLocation()
    let distance = hypot(point.x - pointerLocation.x, point.y - pointerLocation.y)
    // Keep short moves brief and long moves visibly smooth without making
    // every click wait for twenty frames. An already placed pointer stays put.
    let frames = distance == 0 ? 0 : Int(min(6, ceil(distance / 120)))
    for step in 0..<frames {
      guard isTargetFocused(targetPID) else {
        throw TargetBoundMouseInputError.targetLostFocus
      }
      let progress = CGFloat(step + 1) / CGFloat(frames)
      let eased = progress * progress * (3 - 2 * progress)
      movePointer(CGPoint(
        x: pointerLocation.x + (point.x - pointerLocation.x) * eased,
        y: pointerLocation.y + (point.y - pointerLocation.y) * eased
      ))
      movementPause()
    }
    guard isTargetFocused(targetPID) else {
      throw TargetBoundMouseInputError.targetLostFocus
    }
    postClicks(point, clickCount, button)
  }

}

func physicalClickRequested(_ arguments: [String: JSONValue]) -> Bool {
  arguments["physical"]?.boolValue == true
}
