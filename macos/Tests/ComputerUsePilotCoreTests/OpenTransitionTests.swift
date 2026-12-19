import ApplicationServices
import XCTest
@testable import ComputerUsePilotCore

@MainActor
final class OpenTransitionTests: XCTestCase {
  func testExactTransitionVerifiesDespiteAXErrorAndDispatchesOnce() throws {
    let f = OpenFixture()
    f.documents = [f.source, f.source, f.destination, f.destination]
    let result = try f.send()
    XCTAssertEqual(result["action"], .string("AXOpen"))
    XCTAssertEqual(result["success"], .bool(true))
    XCTAssertEqual(result["verified"], .bool(true))
    XCTAssertEqual(f.dispatches, 1)
    XCTAssertTrue(f.documents.isEmpty)
  }

  func testNoVerificationWithoutExactStableTransitionInOriginalWindow() throws {
    for change: (OpenFixture) -> Void in [
      { $0.documents = [$0.destination, $0.destination] },
      { $0.documents = [$0.source, $0.source] },
      { $0.documents = [$0.source, "file:///other/Same%20Name/", $0.destination] },
      { $0.documents = [$0.source, $0.destination, $0.source] },
      { $0.documents = [nil, $0.destination] },
      { $0.documents = [$0.source, nil] },
      { $0.target = nil },
      { $0.target = "https://example.com/parent/Same%20Name/" },
      { $0.target = "file://server/parent/Same%20Name/" },
      { $0.target = "file:///parent/same%20name/" },
      { $0.replaceWindow = true },
      { $0.changeOwner = true }
    ] {
      let f = OpenFixture()
      change(f)
      let result = try f.send()
      XCTAssertEqual(result["verified"], .bool(false))
      XCTAssertEqual(result["axError"], .number(-25205))
      XCTAssertEqual(f.dispatches, 1)
    }
  }

  func testDispatchSuccessAloneIsNotVerification() throws {
    let f = OpenFixture()
    f.target = nil
    let result = try f.send(.success)
    XCTAssertNil(result["axError"])
    XCTAssertEqual(result["success"], .bool(true))
    XCTAssertEqual(result["verified"], .bool(false))
    XCTAssertEqual(f.dispatches, 1)
  }

  func testUnrelatedNavigationCannotOverrideARejectedDispatch() {
    let f = OpenFixture()
    XCTAssertThrowsError(try f.send(.actionUnsupported)) {
      XCTAssertEqual(($0 as? PilotRuntimeError)?.code, "input_delivery_uncertain")
    }
    XCTAssertEqual(f.dispatches, 1)
  }
}

@MainActor
private final class OpenFixture {
  let app = AXUIElementCreateApplication(101), window = AXUIElementCreateApplication(102)
  let item = AXUIElementCreateApplication(103), other = AXUIElementCreateApplication(104)
  let source = "file:///parent/", destination = "file:///parent/Same%20Name/"
  var target: String? = "file:///parent/Same%20Name"
  lazy var documents: [String?] = [source, destination, destination]
  var dispatches = 0, replaceWindow = false, changeOwner = false
  lazy var windows = WindowTargeting(attributeReader: { [unowned self] element, name in
    switch name {
    case kAXWindowsAttribute: return [replaceWindow && dispatches > 0 ? other : window] as CFArray
    case kAXWindowAttribute: return window
    case kAXTitleAttribute: return "Same Name" as CFString
    case kAXURLAttribute where element == item && dispatches == 0:
      return target.flatMap { URL(string: $0) } as CFURL?
    case kAXDocumentAttribute where element == window:
      return (documents.isEmpty ? source : documents.removeFirst()) as CFString?
    default: return nil
    }
  }, focusRequester: { _ in XCTFail("No focus") }, raiseRequester: { _ in XCTFail("No raise") })

  func send(_ error: AXError = .attributeUnsupported) throws -> [String: JSONValue] {
    let pilot = AccessibilityPilot(initialCursorPresenter: {}, windowTargets: windows)
    _ = windows.list(app: app, pid: 101)
    return try pilot.performAdvertisedAction("open", supported: ["AXOpen"], prepareOpen: {
      OpenTransition(element: self.item, pid: 101, windowID: 1, windows: self.windows,
        owner: { _ in self.changeOwner && self.dispatches > 0 ? 999 : 101 }, pause: {})
    }) { _ in
      self.dispatches += 1
      return error
    }
  }
}
