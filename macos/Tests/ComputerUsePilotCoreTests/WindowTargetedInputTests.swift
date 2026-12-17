import AppKit
import XCTest
@testable import ComputerUsePilotCore

@MainActor
final class WindowTargetedInputTests: XCTestCase {
  func testColdWindowGetsExactlyOneFreshClickAfterFocusSettles() throws {
    let fixture = Fixture()
    fixture.readyAfterReads = 3
    fixture.afterPost = { state in
      if state.events.last?.type == .leftMouseDown {
        XCTAssertGreaterThanOrEqual(state.readinessReads, 3, "First mouse must not be spent gaining focus")
      }
    }
    XCTAssertTrue(fixture.click().ok)
    XCTAssertEqual(fixture.events.compactMap { NSEvent(cgEvent: $0)?.type }, [.appKitDefined, .leftMouseDown, .leftMouseUp])
    let activation = try XCTUnwrap(fixture.events.first.flatMap { NSEvent(cgEvent: $0) })
    XCTAssertEqual(activation.subtype, .applicationActivated)
    XCTAssertEqual(activation.windowNumber, 0, "A mouse activation would consume the first click in Safari")
    let times = fixture.events.map(\.timestamp)
    XCTAssertEqual(times, times.sorted(), "The mouse must not predate activation")
    XCTAssertGreaterThan(try XCTUnwrap(times.last), try XCTUnwrap(times.first))
  }

  func testWarmBackgroundWindowSkipsActivation() {
    let fixture = Fixture()
    fixture.alreadyActive = true
    XCTAssertTrue(fixture.click().ok)
    XCTAssertEqual(fixture.events.map(\.type), [.leftMouseDown, .leftMouseUp])
  }

  func testDifferentOrMissingKeyWindowRefusesBeforeAppNotification() {
    for change: (Fixture) -> Void in [{ $0.wrongKeyWindow = true }, { $0.missingKeyWindow = true },
                                      { $0.loseFocusOnBoundsRead = 2 }] {
      let fixture = Fixture()
      change(fixture)
      XCTAssertEqual(fixture.click().error?.code, "window_focus_failed")
      XCTAssertTrue(fixture.events.isEmpty)
    }
  }

  func testMissingReadinessOrChangedTargetWindowNeverSpendsTheClick() {
    for change: (Fixture) -> Void in [{ $0.readyAfterReads = .max }, { $0.afterPost = { $0.wrongKeyWindow = true } }] {
      let fixture = Fixture()
      change(fixture)
      XCTAssertEqual(fixture.click().error?.code, "window_focus_failed")
      XCTAssertEqual(fixture.events.compactMap { NSEvent(cgEvent: $0)?.type }, [.appKitDefined])
    }
  }

  func testKeyFocusLostDuringFinalGeometryReadPreventsMouseDown() {
    let fixture = Fixture()
    fixture.alreadyActive = true
    fixture.loseFocusOnBoundsRead = 3 // initial resolution, feedback check, dispatch check
    XCTAssertFalse(fixture.click().ok)
    XCTAssertTrue(fixture.events.isEmpty)
  }

  func testMissingUserWindowRefusesBeforeActivation() {
    let fixture = Fixture()
    fixture.userWindow = nil
    XCTAssertEqual(fixture.click().error?.code, "window_focus_failed")
    XCTAssertTrue(fixture.events.isEmpty)
  }

  func testUserKeyWindowIsPinnedEvenWhenFrontPIDIsUnchanged() {
    for count in 1...3 {
      let fixture = Fixture()
      fixture.afterPost = { if $0.events.count == count { $0.userWindow = 20002 } }
      XCTAssertEqual(fixture.click().error?.code, "input_delivery_uncertain")
      XCTAssertEqual(fixture.events.count, count == 1 ? 1 : 3)
    }
  }

  func testCannotSwitchKeyWindowsInTheUsersOwnForegroundApp() {
    let fixture = Fixture()
    fixture.front = fixture.pid
    fixture.wrongKeyWindow = true
    XCTAssertFalse(fixture.click().ok)
    XCTAssertTrue(fixture.events.isEmpty)
  }

  func testRequestWaitsForCursorBeforePostingOnlyToPinnedWindowWithoutMovingPointer() throws {
    let fixture = Fixture()
    fixture.travelTime = 0.15
    var arrival = ContinuousClock.now
    fixture.onFeedback = { arrival = .now + .seconds($0.travelTime) }
    fixture.afterPost = { _ in XCTAssertGreaterThanOrEqual(ContinuousClock.now, arrival) }
    let response = fixture.click()
    XCTAssertTrue(response.ok, response.error?.message ?? "")
    let result = try XCTUnwrap(response.result?.objectValue)
    XCTAssertEqual(result["method"], .string("window_targeted"))
    XCTAssertEqual(result["verified"], .bool(false))
    XCTAssertEqual(result["dispatchAttempted"], .bool(true))
    XCTAssertEqual(result["nativeWindowID"], .number(4242))
    XCTAssertEqual(result["dispatchPID"], .number(Double(fixture.pid)))
    XCTAssertEqual(fixture.points, [CGPoint(x: -250, y: 100)])
    XCTAssertEqual(fixture.events.compactMap { NSEvent(cgEvent: $0)?.type }, [.appKitDefined, .leftMouseDown, .leftMouseUp])
    for event in fixture.events.dropFirst() {
      XCTAssertEqual(NSEvent(cgEvent: event)?.windowNumber, 4242)
      XCTAssertEqual(event.location, fixture.points.first)
      XCTAssertEqual(event.getIntegerValueField(SyntheticAppFocus.windowUnderPointerField), 4242)
      XCTAssertEqual(event.getIntegerValueField(SyntheticAppFocus.windowThatCanHandleEventField), 4242)
    }
  }

  func testUnknownOrUnsafeTargetRefusesBeforeFeedbackOrDispatch() {
    let invalid: [(Fixture) -> Void] = [
      { $0.owner = nil }, { $0.owner = 100 }, { $0.nativeID = nil }, { $0.nativeID = 0 },
      { $0.front = nil }, { $0.minimized = true }, { $0.hasSheet = true },
      { $0.live = false }, { $0.origin.x = 0 }, { $0.size.width = .infinity }
    ]
    for change in invalid {
      let fixture = Fixture()
      change(fixture)
      XCTAssertFalse(fixture.click().ok)
      XCTAssertTrue(fixture.points.isEmpty)
      XCTAssertTrue(fixture.events.isEmpty)
    }
  }

  func testFeedbackCannotInvalidateDispatchChecks() {
    for change: (Fixture) -> Void in [{ $0.front = 200 }, { $0.origin.x += 1 },
                                      { $0.nativeID = 4243 }, { $0.owner = 500 }, { $0.hasSheet = true }] {
      let fixture = Fixture()
      fixture.onFeedback = change
      XCTAssertFalse(fixture.click().ok)
      XCTAssertEqual(fixture.points.count, 1)
      XCTAssertTrue(fixture.events.isEmpty)
    }
  }

  func testFrontAppChangeStopsDispatchAndBalancesAnyMouseDown() {
    for count in 1...3 {
      let fixture = Fixture()
      fixture.afterPost = { if $0.events.count == count { $0.front = 200 } }
      XCTAssertEqual(fixture.click().error?.code, "input_delivery_uncertain")
      XCTAssertEqual(fixture.events.count, count == 1 ? 1 : 3)
    }
  }

  func testWindowMovesAfterActivationOrDuringClick() {
    for count in 1...2 {
      let fixture = Fixture()
      fixture.afterPost = { if $0.events.count == count { $0.origin.y += 5 } }
      XCTAssertEqual(fixture.click().error?.code, "input_delivery_uncertain")
      XCTAssertEqual(fixture.events.count, count == 1 ? 1 : 3)
    }
  }

  func testNeverReleasesIntoAReownedWindow() {
    let fixture = Fixture()
    fixture.afterPost = { if $0.events.last?.type == .leftMouseDown { $0.owner = 500 } }
    XCTAssertEqual(fixture.click().error?.code, "input_delivery_uncertain")
    XCTAssertEqual(fixture.events.count, 2)
  }

  func testForegroundWindowSkipsSyntheticActivationAndCursorCanBeDisabled() {
    let fixture = Fixture()
    fixture.front = fixture.pid
    XCTAssertTrue(fixture.click(showCursor: false).ok)
    XCTAssertEqual(fixture.events.map(\.type), [.leftMouseDown, .leftMouseUp])
    XCTAssertTrue(fixture.points.isEmpty)
  }
}

@MainActor
private final class Fixture: ComputerUseCursorPresenting {
  // NSRunningApplication lookup needs a registered PID. All AX and input
  // operations below use doubles and never address the real application.
  let pid = NSWorkspace.shared.frontmostApplication!.processIdentifier
  lazy var owner: pid_t? = pid
  var nativeID: CGWindowID? = 4242
  var front: pid_t? = 999
  var userWindow: pid_t? = 20001
  var loseFocusOnBoundsRead: Int?
  var boundsReads = 0
  var readyAfterReads = 1
  var readinessReads = 0
  var alreadyActive = false
  var wrongKeyWindow = false
  var missingKeyWindow = false
  var minimized = false
  var live = true
  var hasSheet = false
  var origin = CGPoint(x: -300, y: 20)
  var size = CGSize(width: 200, height: 300)
  var events: [CGEvent] = []
  var points: [CGPoint] = []
  var travelTime: TimeInterval = 0
  var onFeedback: (Fixture) -> Void = { _ in }
  var afterPost: (Fixture) -> Void = { _ in }

  func click(showCursor: Bool = true) -> PilotResponse {
    let window = AXUIElementCreateSystemWide()
    let sheet = AXUIElementCreateApplication(42)
    let target = AXUIElementCreateApplication(pid)
    let windows = WindowTargeting(attributeReader: { [self] element, name in
      switch name {
      case kAXFrontmostAttribute:
        if alreadyActive || front == pid { return kCFBooleanTrue }
        guard !events.isEmpty else { return kCFBooleanFalse }
        readinessReads += 1
        return (readinessReads >= readyAfterReads) as CFBoolean
      case kAXFocusedWindowAttribute:
        if !CFEqual(element, target) { return userWindow.map(AXUIElementCreateApplication) }
        if missingKeyWindow { return nil }
        return wrongKeyWindow ? sheet : window
      case kAXWindowsAttribute: return (live ? [window] : []) as CFArray
      case kAXChildrenAttribute: return (hasSheet ? [sheet] : []) as CFArray
      case kAXRoleAttribute: return (CFEqual(element, sheet) ? kAXSheetRole : kAXWindowRole) as CFString
      case kAXMinimizedAttribute: return minimized as CFBoolean
      case kAXPositionAttribute: return AXValueCreate(.cgPoint, &origin)
      case kAXSizeAttribute:
        boundsReads += 1
        if boundsReads == loseFocusOnBoundsRead { wrongKeyWindow = true }
        return AXValueCreate(.cgSize, &size)
      default: return nil
      }
    }, focusRequester: { _ in XCTFail("Requested focus") }, raiseRequester: { _ in XCTFail("Raised window") })
    _ = windows.list(app: AXUIElementCreateApplication(pid), pid: pid)
    boundsReads = 0
    let input = WindowTargetedInput(nativeID: { [self] _ in nativeID }, owner: { [self] _ in owner },
      frontPID: { [self] in front }, post: { [self] event, destination in
        XCTAssertEqual(destination, pid)
        events.append(event)
        afterPost(self)
      })
    let physical = TargetBoundMouseInput(isTargetFocused: { _ in XCTFail("Physical route"); return false },
      currentPointerLocation: { XCTFail("Read pointer"); return .zero },
      postClicks: { _, _, _ in XCTFail("Physical click") }, movePointer: { _ in XCTFail("Pointer warp") })
    let support = TargetAccessibilitySupport(setManualAccessibility: { _, _ in XCTFail("AX write"); return .failure })
    let pilot = AccessibilityPilot(cursorOverlay: self, initialCursorPresenter: { XCTFail("Premature cursor") },
      targetAccessibilitySupport: support, windowTargets: windows,
      accessibilityTrusted: { true }, windowInput: input, physicalInput: physical)
    return pilot.handle(PilotRequest(id: "click", command: "click", arguments: [
      "window_targeted": .bool(true), "pid": .number(Double(pid)), "window_id": .number(1),
      "x": .number(-250), "y": .number(100), "showCursor": .bool(showCursor)
    ]))
  }

  func showAtMainScreenCenter() { XCTFail("Unexpected center cursor") }
  func hideForCapture() -> Bool { XCTFail("Physical cursor path"); return false }
  func restoreAfterCapture(_ shouldRestore: Bool) {}
  func showClick(at point: CGPoint) -> TimeInterval {
    points.append(point)
    onFeedback(self)
    return travelTime
  }
}
