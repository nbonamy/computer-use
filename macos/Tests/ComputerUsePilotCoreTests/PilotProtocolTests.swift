import AppKit
import CoreGraphics
import XCTest
@testable import ComputerUsePilotCore

final class PilotProtocolTests: XCTestCase {
  @MainActor
  func testAppLabelDoesNotExposeProcessIdentity() {
    XCTAssertEqual(AccessibilityPilot.appLabel(path: "/Applications/Example.app", bundleID: "com.example", name: "Example"),
      "App=/Applications/Example.app (bundleID com.example)")
    XCTAssertEqual(AccessibilityPilot.appLabel(path: nil, bundleID: nil, name: "Example"), "App=Example (bundleID unknown)")
    XCTAssertEqual(AccessibilityPilot.appLabel(path: nil, bundleID: nil, name: nil), "App=unknown (bundleID unknown)")
  }

  func testGuardedShortcutRequiresPIDAndApplicationScope() {
    let valid: [String: JSONValue] = ["pid": .number(101), "window_id": .number(1),
      "key": .string("Super+n"), "require_key_window": .bool(true)]
    XCTAssertNoThrow(try PilotArguments.validate(command: "press_key", arguments: valid))
    for change: [String: JSONValue] in [["pid": .null], ["pid": .number(0)],
        ["accessibilityScope": .string("menu_bar")], ["require_key_window": .string("true")]] {
      XCTAssertThrowsError(try PilotArguments.validate(command: "press_key", arguments: valid.merging(change) { _, new in new }))
    }
  }

  @MainActor
  func testAdvertisedSecondaryActionsPreserveNonfatalAXStatusWithoutRetry() throws {
    let pilot = AccessibilityPilot(initialCursorPresenter: {})
    for action in ["AXOpen", "AXConfirm"] {
      for status in [AXError.cannotComplete, .attributeUnsupported] {
        var dispatched: [String] = []
        let result = try pilot.performAdvertisedAction(String(action.dropFirst(2)).lowercased(), supported: [action]) {
          dispatched.append($0)
          return status
        }
        XCTAssertEqual(dispatched, [action])
        XCTAssertEqual(result["action"], .string(action))
        XCTAssertEqual(result["success"], .bool(true))
        XCTAssertEqual(result["verified"], .bool(false))
        XCTAssertEqual(result["axError"], .number(Double(status.rawValue)))
      }
    }
  }

  @MainActor
  func testSecondaryActionRejectsUnadvertisedOrUnsupportedCommands() throws {
    let pilot = AccessibilityPilot(initialCursorPresenter: {})
    XCTAssertThrowsError(try pilot.performAdvertisedAction("open", supported: ["AXConfirm"]) { _ in
      XCTFail("Unadvertised actions must never dispatch")
      return .cannotComplete
    }) {
      XCTAssertEqual(($0 as? PilotRuntimeError)?.code, "action_unavailable")
    }
    var calls = 0
    XCTAssertThrowsError(try pilot.performAdvertisedAction("confirm", supported: ["AXConfirm"]) { _ in
      calls += 1
      return .actionUnsupported
    }) {
      XCTAssertEqual(($0 as? PilotRuntimeError)?.code, "action_unavailable")
    }
    XCTAssertEqual(calls, 1)
  }

  @MainActor
  func testFindAppsIncludesSystemCryptexAppsOnce() throws {
    let directory = URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications")
    let apps = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    guard let app = apps?.first(where: { $0.pathExtension == "app" }),
          let id = Bundle(url: app)?.bundleIdentifier else { throw XCTSkip("No system Cryptex app installed") }
    let pilot = AccessibilityPilot(initialCursorPresenter: {}, accessibilityTrusted: { false })
    for key in ["query", "bundleIdentifier"] {
      let response = pilot.handle(PilotRequest(id: key, command: "find_apps", arguments: [key: .string(id)]))
      guard case .array(let matches) = response.result?.objectValue?["apps"] else {
        return XCTFail("Missing installed apps")
      }
      let paths = matches.compactMap { $0.objectValue?["path"]?.stringValue }
      XCTAssertEqual(paths.filter { URL(fileURLWithPath: $0).resolvingSymlinksInPath() == app.resolvingSymlinksInPath() }.count, 1, key)
    }
  }

  @MainActor
  func testInvalidWindowTargetedClicksFailBeforeAnyCursorOrInputEffect() {
    var effects = 0
    let pilot = AccessibilityPilot(initialCursorPresenter: { effects += 1 })
    let valid: [String: JSONValue] = ["app": .string("Example"), "window_id": .number(1),
      "window_targeted": .bool(true), "x": .number(20), "y": .number(30)]
    let invalid: [[String: JSONValue]] = [
      ["app": .string("  ")], ["pid": .number(0)], ["pid": .number(0.5)], ["pid": .number(1e12)],
      ["physical": .bool(true)], ["selector": .object([:])], ["element_index": .number(3)],
      ["elementIndex": .number(3)], ["mouse_button": .string("right")], ["click_count": .number(2)],
      ["accessibilityScope": .string("menu_bar")], ["window_targeted": .string("true")],
      ["x": .number(.infinity)], ["y": .number(.nan)], ["x": .null]
    ]
    for patch in invalid {
      let response = pilot.handle(PilotRequest(id: "bad-window-click", command: "click",
        arguments: valid.merging(patch) { _, new in new }))
      XCTAssertEqual(response.error?.code, "invalid_request")
    }
    for key in ["app", "window_id", "x", "y"] {
      var arguments = valid
      arguments.removeValue(forKey: key)
      XCTAssertEqual(pilot.handle(PilotRequest(id: "missing-window-click", command: "click", arguments: arguments)).error?.code, "invalid_request")
    }
    XCTAssertEqual(effects, 0)
  }

  @MainActor
  func testTypingOnlyTypesSoAnyMethodFailsBeforeSideEffects() {
    var effects = 0
    let pilot = AccessibilityPilot(initialCursorPresenter: { effects += 1 })
    for method: JSONValue in [.string("paste"), .string("keyboard"), .string("unknown"), .bool(true), .null] {
      let response = pilot.handle(PilotRequest(id: "invalid-method", command: "type_text",
        arguments: ["window_id": .number(1), "text": .string("hello"), "method": method]))
      XCTAssertEqual(response.error?.code, "invalid_request")
      XCTAssertTrue(response.error?.message.contains("method") == true)
    }
    XCTAssertEqual(effects, 0)
  }

  @MainActor
  func testAmbiguousCommandsRejectMissingWindowBeforeAnySideEffects() {
    var cursorCount = 0
    let capturer = FakeScreenCapturer()
    let pilot = AccessibilityPilot(initialCursorPresenter: { cursorCount += 1 }, screenCapturer: capturer)
    let commands = ["get_app_state", "screenshot", "focus_app", "click", "dismiss",
      "type_text", "press_key", "drag", "perform_secondary_action", "paste",
      "select_text", "set_value", "scroll"]
    for command in commands {
      for scope in ["application", "menu_bar"] {
        if command == "get_app_state" && scope == "menu_bar" { continue }
        let result = pilot.handle(PilotRequest(id: command, command: command,
          arguments: ["accessibilityScope": .string(scope)]))
        XCTAssertFalse(result.ok, command)
        XCTAssertEqual(result.error?.code, "invalid_request", command)
        XCTAssertTrue(result.error?.message.contains("window_id is required") == true, command)
      }
    }
    XCTAssertEqual(cursorCount, 0)
    XCTAssertTrue(capturer.windowProcessIdentifiers.isEmpty)
  }

  @MainActor
  func testWindowIDMustBeAPositiveInteger() {
    let pilot = AccessibilityPilot(initialCursorPresenter: {})
    for value: JSONValue in [.null, .number(0), .number(-1), .number(1.5), .string("1"), .number(1e100)] {
      let result = pilot.handle(PilotRequest(id: "invalid-window", command: "press_key", arguments: ["window_id": value]))
      XCTAssertFalse(result.ok)
      XCTAssertEqual(result.error?.code, "invalid_request")
    }
  }

  @MainActor
  func testCaptureEncodingPreservesCoordinateMappingAndDefaultsToPNG() throws {
    let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try XCTUnwrap(context.makeImage())
    for (arguments, mime, prefix): ([String: JSONValue], String, [UInt8]) in [
      ([:], "image/png", [137,80,78,71]), (["imageFormat": .string("jpeg")], "image/jpeg", [255,216])] {
      let options = try CaptureOptions(arguments)
      let value = try XCTUnwrap(options.encode(image, logicalWidth: 320).objectValue)
      XCTAssertEqual(value["mimeType"], .string(mime))
      XCTAssertEqual(value["scaleFactor"], .number(2))
      let bytes = try XCTUnwrap(Data(base64Encoded: value["dataBase64"]?.stringValue ?? ""))
      XCTAssertTrue(bytes.starts(with: prefix))
    }
    let preview = try CaptureOptions(["maxImageWidth": .number(1280)])
    XCTAssertEqual(preview.size(width: 3360, height: 2100), CGSize(width: 1280, height: 800))
    XCTAssertEqual(preview.size(width: 640, height: 320), CGSize(width: 640, height: 320))
    for command in ["screenshot", "get_app_state"] {
      XCTAssertThrowsError(try PilotArguments.validate(command: command, arguments: ["imageFormat": .string("gif"), "window_id": .number(1)]))
      XCTAssertThrowsError(try PilotArguments.validate(command: command, arguments: ["maxImageWidth": .number(-1), "window_id": .number(1)]))
    }
  }

  @MainActor
  func testScreenshotUsesTheExplicitWindow() {
    let capturer = FakeScreenCapturer()
    let pid = try! XCTUnwrap(NSWorkspace.shared.frontmostApplication).processIdentifier
    let pilot = AccessibilityPilot(initialCursorPresenter: {}, screenCapturer: capturer, windowTargets: fakeWindowTargets(pid: pid))

    let response = pilot.handle(PilotRequest(
      id: "window-shot",
      command: "screenshot",
      arguments: ["pid": .number(Double(pid)), "window_id": .number(1)]
    ))

    XCTAssertTrue(response.ok)
    XCTAssertEqual(response.result?.objectValue?["scope"]?.stringValue, "window")
    XCTAssertEqual(capturer.windowProcessIdentifiers, [pid])
    XCTAssertTrue(capturer.screenDisplayIdentifiers.isEmpty)
  }

  @MainActor
  func testTransientLookupRecoversOnlyTheOriginalAppAndStillRequiresTheWindow() throws {
    let app = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
    let pid = app.processIdentifier
    let capture = FakeScreenCapturer()
    var reads = 0
    let pilot = AccessibilityPilot(initialCursorPresenter: {}, screenCapturer: capture,
      targetAccessibilitySupport: TargetAccessibilitySupport(setManualAccessibility: { _, _ in .notImplemented },
        isChromiumBrowser: { _ in false }), windowTargets: fakeWindowTargets(pid: pid),
      lookupApplication: { requested in
        XCTAssertEqual(requested, pid)
        reads += 1
        return reads % 3 == 2 ? nil : app
      })
    func read(_ window: Double) -> PilotResponse {
      pilot.handle(PilotRequest(id: nil, command: "screenshot",
        arguments: ["pid": .number(Double(pid)), "window_id": .number(window)]))
    }
    XCTAssertTrue(read(1).ok)
    XCTAssertEqual(read(99).error?.code, "window_not_found")
    XCTAssertEqual(reads, 6)
    XCTAssertEqual(capture.windowProcessIdentifiers, [pid])
  }

  @MainActor
  func testLostOrChangedProcessStopsAfterOneReadOnlyRecheck() throws {
    let app = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
    let pid = app.processIdentifier
    let other = NSWorkspace.shared.runningApplications.first { $0.processIdentifier != pid }
    for replacement in [nil, other] {
      let capture = FakeScreenCapturer()
      var reads = 0
      let pilot = AccessibilityPilot(initialCursorPresenter: {}, screenCapturer: capture,
        targetAccessibilitySupport: TargetAccessibilitySupport(setManualAccessibility: { _, _ in .notImplemented },
          isChromiumBrowser: { _ in false }), windowTargets: fakeWindowTargets(pid: pid),
        lookupApplication: { requested in
          XCTAssertEqual(requested, pid)
          reads += 1
          return reads == 1 ? app : reads == 2 ? nil : replacement
        })
      let response = pilot.handle(PilotRequest(id: nil, command: "screenshot",
        arguments: ["pid": .number(Double(pid)), "window_id": .number(1), "app": .string("Ignored")]))
      XCTAssertEqual(response.error?.code, "app_not_found")
      XCTAssertFalse(response.error?.message.lowercased().contains("pid") ?? true)
      XCTAssertEqual(reads, 3)
      XCTAssertTrue(capture.windowProcessIdentifiers.isEmpty)
    }
  }

  @MainActor
  func testScreenshotCapturesARequestedFullScreen() {
    let capturer = FakeScreenCapturer()
    let pilot = AccessibilityPilot(initialCursorPresenter: {}, screenCapturer: capturer)

    let response = pilot.handle(PilotRequest(
      id: "screen-shot",
      command: "screenshot",
      arguments: ["scope": .string("screen"), "displayId": .number(42)]
    ))

    XCTAssertTrue(response.ok)
    XCTAssertEqual(response.result?.objectValue?["scope"]?.stringValue, "screen")
    XCTAssertEqual(capturer.screenDisplayIdentifiers, [42])
    XCTAssertTrue(capturer.windowProcessIdentifiers.isEmpty)
  }

  @MainActor
  func testScreenshotResolvesBundleAndPathSelectorsWithoutFallingBack() throws {
    let app = try XCTUnwrap(NSWorkspace.shared.runningApplications.first(where: {
      $0.bundleIdentifier != nil && $0.bundleURL != nil && !$0.isTerminated
    }))
    let capturer = FakeScreenCapturer()
    let pilot = AccessibilityPilot(initialCursorPresenter: {}, screenCapturer: capturer, windowTargets: fakeWindowTargets(pid: app.processIdentifier))

    let byBundle = pilot.handle(PilotRequest(
      id: "bundle-shot",
      command: "screenshot",
      arguments: ["bundleIdentifier": .string(try XCTUnwrap(app.bundleIdentifier)), "window_id": .number(1)]
    ))
    let byPath = pilot.handle(PilotRequest(
      id: "path-shot",
      command: "screenshot",
      arguments: ["path": .string(try XCTUnwrap(app.bundleURL).path), "window_id": .number(1)]
    ))

    XCTAssertTrue(byBundle.ok)
    XCTAssertTrue(byPath.ok)
    XCTAssertEqual(capturer.windowProcessIdentifiers, [app.processIdentifier, app.processIdentifier])
  }

  @MainActor
  func testScreenshotRejectsUnknownScopesAndInvalidDisplayIdentifiers() {
    let capturer = FakeScreenCapturer()
    let pilot = AccessibilityPilot(initialCursorPresenter: {}, screenCapturer: capturer)

    for arguments: [String: JSONValue] in [
      ["scope": .string("desktop")],
      ["scope": .string("screen"), "displayId": .number(0)]
    ] {
      let response = pilot.handle(PilotRequest(id: "invalid-shot", command: "screenshot", arguments: arguments))
      XCTAssertFalse(response.ok)
      XCTAssertEqual(response.error?.code, "invalid_request")
    }
  }

  @MainActor
  func testScreenCapturePermissionUsesTheCaptureProvider() {
    let capturer = FakeScreenCapturer()
    capturer.isTrusted = false
    capturer.requestResult = true
    let pilot = AccessibilityPilot(initialCursorPresenter: {}, screenCapturer: capturer)

    let status = pilot.handle(PilotRequest(id: "status", command: "status"))
    let requested = pilot.handle(PilotRequest(id: "request", command: "request_screen_capture"))

    XCTAssertEqual(status.result?.objectValue?["screenCaptureTrusted"]?.boolValue, false)
    XCTAssertEqual(requested.result?.objectValue?["screenCaptureTrusted"]?.boolValue, true)
    XCTAssertEqual(capturer.requestCount, 1)
  }

  func testCursorTravelIsImmediateAtRestAndScalesFrom150To250Milliseconds() {
    XCTAssertEqual(computerUseCursorAnimationDuration(for: 0), 0)
    XCTAssertEqual(computerUseCursorAnimationDuration(for: 0.4), 0)
    XCTAssertEqual(computerUseCursorAnimationDuration(for: 10), 0.15)
    XCTAssertEqual(computerUseCursorAnimationDuration(for: 800), 0.20)
    XCTAssertEqual(computerUseCursorAnimationDuration(for: 2_000), 0.25)
    XCTAssertEqual(computerUseCursorAnimationDuration(for: 6_000), 0.25)
  }

  @MainActor
  func testMenuBarScopeExposesNormallyHiddenMacChromeRoles() {
    let pilot = AccessibilityPilot(initialCursorPresenter: {})

    XCTAssertTrue(pilot.shouldHideMacChromeRole("menu bar item", includeMacChrome: false))
    XCTAssertFalse(pilot.shouldHideMacChromeRole("menu bar item", includeMacChrome: true))
    XCTAssertFalse(pilot.shouldHideMacChromeRole("button", includeMacChrome: false))
  }

  @MainActor
  func testPilotPresentsTheInitialCursorOnlyOnTheFirstRequest() {
    var presentationCount = 0
    let pilot = AccessibilityPilot(initialCursorPresenter: { presentationCount += 1 })

    _ = pilot.handle(PilotRequest(id: "first", command: "ping"))
    _ = pilot.handle(PilotRequest(id: "second", command: "ping"))

    XCTAssertEqual(presentationCount, 1)
  }

  @MainActor
  func testScreenshotDoesNotPresentTheComputerUseCursor() {
    var presentationCount = 0
    let capturer = FakeScreenCapturer()
    let pilot = AccessibilityPilot(
      initialCursorPresenter: { presentationCount += 1 },
      screenCapturer: capturer
    )

    let response = pilot.handle(PilotRequest(
      id: "screen-shot",
      command: "screenshot",
      arguments: ["scope": .string("screen")]
    ))

    XCTAssertTrue(response.ok)
    XCTAssertEqual(presentationCount, 0)
  }

  @MainActor
  func testScreenshotTemporarilyHidesAndRestoresAnExistingCursor() {
    var events: [String] = []
    let cursor = FakeCursorOverlay(events: { events.append($0) })
    let capturer = FakeScreenCapturer(onCapture: { events.append("capture") })
    let pilot = AccessibilityPilot(
      cursorOverlay: cursor,
      initialCursorPresenter: { cursor.showAtMainScreenCenter() },
      screenCapturer: capturer
    )

    _ = pilot.handle(PilotRequest(id: "show", command: "ping"))
    _ = pilot.handle(PilotRequest(
      id: "screen-shot",
      command: "screenshot",
      arguments: ["scope": .string("screen")]
    ))

    XCTAssertEqual(events, ["show", "hide-for-capture", "capture", "restore-after-capture"])
  }

  @MainActor
  func testCursorlessRequestDoesNotHideAnExistingCursor() {
    var events: [String] = []
    let cursor = FakeCursorOverlay(events: { events.append($0) })
    let pilot = AccessibilityPilot(
      cursorOverlay: cursor,
      initialCursorPresenter: { cursor.showAtMainScreenCenter() }
    )

    _ = pilot.handle(PilotRequest(id: "show", command: "ping"))
    _ = pilot.handle(PilotRequest(
      id: "background-status",
      command: "status",
      arguments: ["showCursor": .bool(false)]
    ))

    XCTAssertEqual(events, ["show"])
  }

  @MainActor
  func testRequestCanSuppressTheComputerUseCursor() {
    var presentationCount = 0
    let pilot = AccessibilityPilot(initialCursorPresenter: { presentationCount += 1 })

    _ = pilot.handle(PilotRequest(
      id: "background-state",
      command: "get_app_state",
      arguments: ["showCursor": .bool(false), "includeScreenshot": .bool(false)]
    ))
    _ = pilot.handle(PilotRequest(
      id: "physical-click",
      command: "click",
      arguments: ["window_id": .number(1), "physical": .bool(true)]
    ))

    XCTAssertEqual(presentationCount, 0)
  }

  func testDecodesRequestWithArguments() throws {
    let data = #"{"id":"abc","command":"get_app_state","arguments":{"maxDepth":2,"app":"Finder"}}"#.data(using: .utf8)!
    let request = try JSONDecoder().decode(PilotRequest.self, from: data)

    XCTAssertEqual(request.id, "abc")
    XCTAssertEqual(request.command, "get_app_state")
    XCTAssertEqual(request.arguments["maxDepth"]?.intValue, 2)
    XCTAssertEqual(request.arguments["app"]?.stringValue, "Finder")
  }

  @MainActor
  func testFindAppsRejectsOutOfRangeIntegerWithoutCrashing() throws {
    let data = #"{"id":"overflow","command":"find_apps","arguments":{"maxResults":1e100}}"#.data(using: .utf8)!
    let request = try JSONDecoder().decode(PilotRequest.self, from: data)
    let pilot = AccessibilityPilot(initialCursorPresenter: {})

    let response = pilot.handle(request)

    XCTAssertEqual(response.id, "overflow")
    XCTAssertEqual(response.ok, false)
    XCTAssertEqual(response.error?.code, "invalid_request")
    XCTAssertEqual(response.error?.message, "maxResults must be an integer.")
  }

  func testIntegerValueRequiresAnExactlyRepresentableInteger() {
    XCTAssertEqual(JSONValue.number(42).intValue, 42)
    XCTAssertNil(JSONValue.number(1.5).intValue)
    XCTAssertNil(JSONValue.number(1e100).intValue)
    XCTAssertNil(JSONValue.number(.infinity).intValue)
  }

  @MainActor
  func testMalformedPIDDoesNotFallBackToTheFrontmostApplication() {
    let pilot = AccessibilityPilot(initialCursorPresenter: {})

    for pid in [JSONValue.number(1e100), .number(Double(Int32.max) + 1)] {
      let response = pilot.handle(
        PilotRequest(id: "invalid-pid", command: "focus_app", arguments: ["pid": pid, "window_id": .number(1)])
      )

      XCTAssertEqual(response.ok, true)
      XCTAssertEqual(response.result?.objectValue?["success"]?.boolValue, false)
      XCTAssertEqual(response.result?.objectValue?["errorCode"]?.stringValue, "invalid_request")
    }
  }

  func testDecodesSelectTextRequestWithElementPath() throws {
    let data = #"{"id":"path-1","command":"select_text","arguments":{"path":"root.children[0].children[1]","text":"hello"}}"#.data(using: .utf8)!
    let request = try JSONDecoder().decode(PilotRequest.self, from: data)

    XCTAssertEqual(request.command, "select_text")
    XCTAssertEqual(request.arguments["path"]?.stringValue, "root.children[0].children[1]")
    XCTAssertEqual(request.arguments["text"]?.stringValue, "hello")
  }

  func testRunnerReturnsHandlerResponseAsJsonLine() throws {
    let runner = StdioPilotRunner { request in
      .success(id: request.id, result: .object(["echo": .string(request.command)]))
    }

    let line = runner.handleLine(#"{"id":"1","command":"ping"}"#)
    let response = try JSONDecoder().decode(PilotResponse.self, from: line.data(using: .utf8)!)

    XCTAssertEqual(response.id, "1")
    XCTAssertEqual(response.ok, true)
    XCTAssertEqual(response.result, .object(["echo": .string("ping")]))
  }

  @MainActor
  func testMainThreadRunnerHandlesRequestOnTheMainThread() throws {
    let runner = StdioPilotRunner(handler: { request in
      XCTAssertTrue(Thread.isMainThread)
      return .success(id: request.id, result: .object(["handled": .bool(true)]))
    }, runHandlerOnMainThread: true)

    let line = runner.handleLine(#"{"id":"main","command":"ping"}"#)
    let response = try JSONDecoder().decode(PilotResponse.self, from: line.data(using: .utf8)!)

    XCTAssertEqual(response.id, "main")
    XCTAssertEqual(response.result, .object(["handled": .bool(true)]))
  }

  func testRunnerRejectsInvalidJson() throws {
    let runner = StdioPilotRunner { request in
      .success(id: request.id, result: .object([:]))
    }

    let line = runner.handleLine("not json")
    let response = try JSONDecoder().decode(PilotResponse.self, from: line.data(using: .utf8)!)

    XCTAssertEqual(response.ok, false)
    XCTAssertEqual(response.error?.code, "invalid_request")
  }

  @MainActor
  func testStatusDoesNotRequireAccessibilityPermission() throws {
    let pilot = AccessibilityPilot(initialCursorPresenter: {})

    let response = pilot.handle(PilotRequest(id: "status-1", command: "status"))

    XCTAssertEqual(response.id, "status-1")
    XCTAssertEqual(response.ok, true)
    XCTAssertNotNil(response.result?.objectValue?["accessibilityTrusted"]?.boolValue)
    XCTAssertNotNil(response.result?.objectValue?["screenCaptureTrusted"]?.boolValue)
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let version = try String(contentsOf: package.appendingPathComponent("VERSION"), encoding: .utf8)
    XCTAssertEqual(response.result?.objectValue?["version"]?.stringValue, version.trimmingCharacters(in: .whitespacesAndNewlines))
    XCTAssertNil(response.result?.objectValue?["protocol"])
  }

  @MainActor
  func testRemovedLegacyCommandsAreUnknown() {
    let pilot = AccessibilityPilot(initialCursorPresenter: {})
    for command in ["focused", "snapshot", "perform"] {
      let response = pilot.handle(PilotRequest(id: command, command: command))
      XCTAssertFalse(response.ok)
      XCTAssertEqual(response.error?.code, "unknown_command")
    }
  }
}

@MainActor
private final class FakeScreenCapturer: ScreenCapturing {
  var isTrusted = true
  var requestResult = true
  var requestCount = 0
  var screenDisplayIdentifiers: [CGDirectDisplayID?] = []
  var windowProcessIdentifiers: [pid_t] = []
  private let onCapture: () -> Void

  init(onCapture: @escaping () -> Void = {}) {
    self.onCapture = onCapture
  }

  func requestAccess() -> Bool {
    requestCount += 1
    return requestResult
  }

  func captureScreen(displayID: CGDirectDisplayID?, options: CaptureOptions) throws -> JSONValue {
    onCapture()
    screenDisplayIdentifiers.append(displayID)
    return .object(["scope": .string("screen"), "success": .bool(true)])
  }

  func captureWindow(application: NSRunningApplication, target: WindowCaptureTarget, options: CaptureOptions) throws -> JSONValue {
    onCapture()
    windowProcessIdentifiers.append(application.processIdentifier)
    return .object(["scope": .string("window"), "success": .bool(true)])
  }
}

@MainActor
private func fakeWindowTargets(pid: pid_t) -> WindowTargeting {
  let window = AXUIElementCreateSystemWide()
  let targeting = WindowTargeting(attributeReader: { _, attribute in
    switch attribute {
    case kAXWindowsAttribute: return [window] as CFArray
    case kAXFocusedWindowAttribute: return window
    case kAXTitleAttribute: return "Test window" as CFString
    case kAXPositionAttribute:
      var point = CGPoint(x: 10, y: 20)
      return AXValueCreate(.cgPoint, &point)
    case kAXSizeAttribute:
      var size = CGSize(width: 800, height: 600)
      return AXValueCreate(.cgSize, &size)
    default: return nil
    }
  })
  _ = targeting.list(app: AXUIElementCreateApplication(pid), pid: pid)
  return targeting
}

@MainActor
private final class FakeCursorOverlay: ComputerUseCursorPresenting {
  private let events: (String) -> Void

  init(events: @escaping (String) -> Void) {
    self.events = events
  }

  func showAtMainScreenCenter() {
    events("show")
  }

  func hideForCapture() -> Bool {
    events("hide-for-capture")
    return true
  }

  func restoreAfterCapture(_ shouldRestore: Bool) {
    if shouldRestore {
      events("restore-after-capture")
    }
  }

  func showClick(at _: CGPoint) -> TimeInterval {
    0
  }
}
