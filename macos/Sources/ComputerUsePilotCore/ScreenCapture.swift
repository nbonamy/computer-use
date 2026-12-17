import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

struct CaptureOptions {
  let jpeg: Bool
  let maxWidth: Int?

  init(_ arguments: [String: JSONValue]) throws {
    let format = arguments["imageFormat"] ?? .string("png")
    guard format == .string("jpeg") || format == .string("png") else {
      throw PilotRuntimeError(code: "invalid_request", message: "imageFormat must be png or jpeg.")
    }
    jpeg = format == .string("jpeg")
    if let value = arguments["maxImageWidth"] {
      guard let width = value.intValue, (320...16384).contains(width) else {
        throw PilotRuntimeError(code: "invalid_request", message: "maxImageWidth must be an integer from 320 to 16384.")
      }
      maxWidth = width
    } else {
      maxWidth = nil
    }
  }

  func size(width: Int, height: Int) -> CGSize {
    guard let maxWidth, width > maxWidth else { return CGSize(width: width, height: height) }
    return CGSize(width: CGFloat(maxWidth), height: max(1, (CGFloat(height) * CGFloat(maxWidth) / CGFloat(width)).rounded()))
  }

  func encode(_ image: CGImage, logicalWidth: CGFloat) throws -> JSONValue {
    let representation = NSBitmapImageRep(cgImage: image)
    let properties: [NSBitmapImageRep.PropertyKey: Any] = jpeg ? [.compressionFactor: 0.7] : [:]
    guard let data = representation.representation(using: jpeg ? .jpeg : .png, properties: properties) else {
      throw PilotRuntimeError(code: "screen_capture_failed", message: "Could not encode the screenshot.")
    }
    let scaleFactor = logicalWidth > 0 ? Double(image.width) / Double(logicalWidth) : 1
    return .object([
      "dataBase64": .string(data.base64EncodedString()),
      "height": .number(Double(image.height)),
      "mimeType": .string(jpeg ? "image/jpeg" : "image/png"),
      "scaleFactor": .number(scaleFactor),
      "width": .number(Double(image.width))
    ])
  }
}

@MainActor
protocol ScreenCapturing {
  var isTrusted: Bool { get }

  func requestAccess() -> Bool
  func captureScreen(displayID: CGDirectDisplayID?, options: CaptureOptions) throws -> JSONValue
  func captureWindow(application: NSRunningApplication, target: WindowCaptureTarget, options: CaptureOptions) throws -> JSONValue
}

@MainActor
final class MacScreenCapturer: ScreenCapturing {
  var isTrusted: Bool {
    CGPreflightScreenCaptureAccess()
  }

  func requestAccess() -> Bool {
    CGRequestScreenCaptureAccess()
  }

  func captureScreen(displayID requestedDisplayID: CGDirectDisplayID?, options: CaptureOptions) throws -> JSONValue {
    try requireAccess()
    let displayID = requestedDisplayID ?? CGMainDisplayID()
    let content = try shareableContent()
    guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
      throw PilotRuntimeError(code: "screen_not_found", message: "Could not find active display \(displayID).")
    }
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let image = try captureImage(filter: filter, options: options)
    let bounds = display.frame
    return .object([
      "image": try options.encode(image, logicalWidth: bounds.width),
      "scope": .string("screen"),
      "screen": .object([
        "bounds": rectDescription(bounds),
        "id": .number(Double(displayID)),
        "isMain": .bool(displayID == CGMainDisplayID())
      ]),
      "success": .bool(true)
    ])
  }

  func captureWindow(application: NSRunningApplication, target: WindowCaptureTarget, options: CaptureOptions) throws -> JSONValue {
    try requireAccess()
    let content = try shareableContent()
    let matches = content.windows.filter {
      $0.owningApplication?.processID == application.processIdentifier
        && $0.windowLayer == 0
        && target.matches(title: $0.title, bounds: $0.frame)
    }
    guard matches.count == 1, let window = matches.first else {
      throw PilotRuntimeError(code: "window_capture_ambiguous", message: "Cannot uniquely match the selected accessibility window for capture. No other window was captured.")
    }
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let image = try captureImage(filter: filter, options: options)
    let bounds = window.frame

    return .object([
      "app": runningApplicationDescription(application),
      "image": try options.encode(image, logicalWidth: bounds.width),
      "scope": .string("window"),
      "window_id": .number(Double(target.windowID)),
      "success": .bool(true),
      "window": .object([
        "bounds": rectDescription(bounds),
        "id": .number(Double(window.windowID)),
        "title": .from(window.title)
      ])
    ])
  }

  private func requireAccess() throws {
    guard isTrusted else {
      throw PilotRuntimeError(
        code: "screen_capture_not_granted",
        message: "Computer Use does not have macOS Screen Recording permission."
      )
    }
  }

  private func shareableContent() throws -> SCShareableContent {
    let result = CallbackResultBox<SCShareableContent>()
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
      result.complete(value: content, error: error)
    }
    do {
      return try result.wait()
    } catch {
      throw PilotRuntimeError(code: "screen_capture_failed", message: error.localizedDescription)
    }
  }

  private func captureImage(filter: SCContentFilter, options: CaptureOptions) throws -> CGImage {
    let configuration = SCStreamConfiguration()
    let scale = max(CGFloat(filter.pointPixelScale), 1)
    let size = options.size(width: max(Int(filter.contentRect.width * scale), 1),
      height: max(Int(filter.contentRect.height * scale), 1))
    configuration.width = Int(size.width)
    configuration.height = Int(size.height)
    configuration.showsCursor = false
    configuration.ignoreShadowsSingleWindow = true
    let result = CallbackResultBox<CGImage>()
    SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
      result.complete(value: image, error: error)
    }
    do {
      return try result.wait()
    } catch {
      throw PilotRuntimeError(code: "screen_capture_failed", message: error.localizedDescription)
    }
  }

  private func rectDescription(_ rect: CGRect) -> JSONValue {
    .object([
      "height": .number(Double(rect.height)),
      "width": .number(Double(rect.width)),
      "x": .number(Double(rect.origin.x)),
      "y": .number(Double(rect.origin.y))
    ])
  }

  private func runningApplicationDescription(_ app: NSRunningApplication) -> JSONValue {
    .object([
      "active": .bool(app.isActive),
      "bundleIdentifier": .from(app.bundleIdentifier),
      "localizedName": .from(app.localizedName),
      "path": .from(app.bundleURL?.path),
      "pid": .number(Double(app.processIdentifier)),
      "terminated": .bool(app.isTerminated)
    ])
  }
}

private final class CallbackResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private let semaphore = DispatchSemaphore(value: 0)
  private var error: Error?
  private var value: Value?

  func complete(value: Value?, error: Error?) {
    lock.lock()
    self.value = value
    self.error = error
    lock.unlock()
    semaphore.signal()
  }

  func wait() throws -> Value {
    semaphore.wait()
    lock.lock()
    defer { lock.unlock() }
    if let error {
      throw error
    }
    guard let value else {
      throw PilotRuntimeError(code: "screen_capture_failed", message: "ScreenCaptureKit returned no image.")
    }
    return value
  }
}
