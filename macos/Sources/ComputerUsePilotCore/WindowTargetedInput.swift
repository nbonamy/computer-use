import AppKit
import ApplicationServices

/// Process-local event delivery only. No HID posting, pointer warp or foreground fallback.
@MainActor
struct WindowTargetedInput {
  var nativeID: (AXUIElement) -> CGWindowID? = SyntheticAppFocus.windowID(of:)
  var owner: (CGWindowID) -> pid_t? = SyntheticAppFocus.ownerPID(ofWindow:)
  var frontPID: () -> pid_t? = SyntheticAppFocus.frontPID
  var post: (CGEvent, pid_t) -> Void = { $0.postToPid($1) }

  func click(at point: CGPoint, pid: pid_t, windows: WindowTargeting,
             resolve: () throws -> (AXUIElement, CGRect), feedback: () -> Void) throws -> CGWindowID {
    let (window, bounds) = try resolve()
    guard point.x.isFinite, point.y.isFinite, bounds.contains(point),
      let id = nativeID(window), id != 0, owner(id) == pid,
      let front = frontPID(), front > 0 else {
      throw PilotRuntimeError(code: "window_mismatch", message: "Cannot verify the click point, window owner or foreground app.")
    }
    let userApp = AXUIElementCreateApplication(front)
    let targetApp = AXUIElementCreateApplication(pid)
    guard let userWindow = windows.focusedWindow(of: userApp),
      front != pid || CFEqual(window, userWindow) else {
      throw PilotRuntimeError(code: "window_focus_failed", message: "Cannot preserve the user's key window. No input was sent.")
    }
    guard SyntheticAppFocus.canStampWindowLocation else {
      throw PilotRuntimeError(code: "action_unavailable", message: "Window-relative click routing is unavailable.")
    }

    func foregroundUnchanged() -> Bool {
      guard let current = windows.focusedWindow(of: userApp) else { return false }
      return CFEqual(current, userWindow) && frontPID() == front
    }
    func targetUnchanged(requireReady: Bool = false) -> Bool {
      guard let (current, frame) = try? resolve() else { return false }
      return CFEqual(window, current) && bounds == frame && (!requireReady || ready())
        && nativeID(current) == id && owner(id) == pid && foregroundUnchanged()
    }
    // AXFrontmost reflects AppKit's local state. The actual front process must
    // stay unchanged even while the destination believes it has become active.
    func ready() -> Bool {
      guard windows.attribute(targetApp, kAXFrontmostAttribute) as? Bool == true,
        let focused = windows.focusedWindow(of: targetApp) else { return false }
      return CFEqual(focused, window)
    }
    let uncertain = PilotRuntimeError(code: "input_delivery_uncertain",
      message: "The target or foreground changed during dispatch. Inspect the result before retrying.")
    let notReady = PilotRuntimeError(code: "window_focus_failed",
      message: "The selected window did not become ready. No mouse click was sent.")
    feedback()
    let cold = !ready()
    guard targetUnchanged() else {
      throw PilotRuntimeError(code: "window_mismatch", message: "The target or foreground changed before dispatch. No input was sent.")
    }
    if cold {
      // A window number here marks activation by mouse. Safari then consumes
      // the first down to focus the page. Notify only the process, and only
      // when its own selected window already matches the requested window.
      guard front != pid, let selected = windows.focusedWindow(of: targetApp),
        CFEqual(selected, window) else { throw notReady }
      guard let activation = SyntheticAppFocus.activationEvent(windowID: 0) else {
        throw PilotRuntimeError(code: "action_unavailable", message: "Could not prepare a background window click.")
      }
      post(activation, pid)
      // Give AppKit and its content process time to settle before mouse-down.
      let start = ContinuousClock.now
      var previousReady = false
      while true {
        guard targetUnchanged() else { throw uncertain }
        let currentReady = ready()
        let elapsed = start.duration(to: .now)
        guard elapsed < .milliseconds(250) else { throw notReady }
        if currentReady && previousReady && elapsed >= .milliseconds(50) { break }
        previousReady = currentReady
        usleep(10_000)
      }
    }

    // Allocate both events before committing to a down. Timestamp each at
    // dispatch so neither predates activation or the readiness checks.
    let (down, up) = try SyntheticAppFocus.targetedClickEvents(at: point, windowID: id, bounds: bounds)
    guard targetUnchanged(requireReady: true) else {
      if cold { throw uncertain }
      throw notReady
    }
    down.timestamp = DispatchTime.now().uptimeNanoseconds
    post(down, pid)
    // Balance a down even on focus loss, but never address a different owner.
    let unchanged = targetUnchanged(requireReady: true)
    guard nativeID(window) == id, owner(id) == pid else { throw uncertain }
    up.timestamp = DispatchTime.now().uptimeNanoseconds
    post(up, pid)
    guard unchanged, foregroundUnchanged() else { throw uncertain }
    return id
  }
}
