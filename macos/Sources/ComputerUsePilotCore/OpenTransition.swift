import ApplicationServices
import Foundation

/// A disappearing AXOpen target can return an error even after navigation.
/// Verify only a stable change in the original window, using native file URLs.
@MainActor
struct OpenTransition {
  private let currentPath: () -> String?
  private let original: String
  private let expected: String
  private let pause: () -> Void

  init?(element: AXUIElement, pid: pid_t, windowID: Int, windows: WindowTargeting,
        owner: @escaping (AXUIElement) -> pid_t = { element in
          var pid: pid_t = 0
          return AXUIElementGetPid(element, &pid) == .success ? pid : 0
        }, pause: @escaping () -> Void = { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }) {
    guard pid > 0, owner(element) == pid else { return nil }
    let app = AXUIElementCreateApplication(pid)
    guard let window = try? windows.resolve(app: app, pid: pid, requested: windowID).element,
      windows.contains(element, window: window), owner(window) == pid,
      let original = Self.fileURL(windows.attribute(window, kAXDocumentAttribute))?.path,
      let expected = Self.fileURL(windows.attribute(element, kAXURLAttribute))?.path,
      original != expected else { return nil }

    self.original = original
    self.expected = expected
    self.pause = pause
    self.currentPath = {
      guard let live = try? windows.resolve(app: app, pid: pid, requested: windowID).element,
        CFEqual(live, window), owner(live) == pid else { return nil }
      return Self.fileURL(windows.attribute(live, kAXDocumentAttribute))?.path
    }
  }

  func verified() -> Bool {
    let deadline = ContinuousClock.now + .milliseconds(180)
    for attempt in 0...8 {
      if attempt > 0 { pause() }
      guard ContinuousClock.now < deadline, let path = currentPath() else { return false }
      if path == original { continue }
      guard path == expected else { return false }
      pause()
      return ContinuousClock.now < deadline && currentPath() == expected && ContinuousClock.now <= deadline
    }
    return false
  }

  private static func fileURL(_ value: CFTypeRef?) -> URL? {
    let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0, encodingInvalidCharacters: false) }
    guard let url, url.isFileURL, url.baseURL == nil, url.user == nil, url.password == nil,
      url.port == nil, url.query == nil, url.fragment == nil,
      ["", "localhost"].contains(url.host ?? ""), url.path.hasPrefix("/"),
      !url.absoluteString.lowercased().contains("%2f"),
      !url.pathComponents.contains(where: { $0 == "." || $0 == ".." }) else { return nil }
    return url
  }
}
