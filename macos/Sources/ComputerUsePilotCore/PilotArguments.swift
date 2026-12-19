import Foundation

enum PilotArguments {
  static func validate(command: String, arguments: [String: JSONValue]) throws {
    let target: Set<String> = ["app", "pid", "path", "bundleIdentifier", "window_id", "accessibilityScope", "showCursor"]
    let indexed: Set<String> = ["element_index", "elementIndex", "selector", "maxDepth"]
    let commands: [String: Set<String>] = [
      "ping": [], "status": [], "list_apps": [], "list_windows": [],
      "request_accessibility": ["prompt", "openSettings"], "request_screen_capture": [],
      "find_apps": ["query", "maxResults"], "launch_app": ["activate"], "focus_app": [],
      "get_app_state": ["imageFormat", "maxImageWidth", "rootElementIndex", "maxDepth", "maxNodes", "maxTextCharacters", "includeElements", "includeTree", "includeDebug", "includeScreenshot", "includeContextSnapshot", "disableDiff", "waitForText", "timeoutMs", "shortcutScope"],
      "screenshot": ["imageFormat", "maxImageWidth", "scope", "displayId"],
      "click": indexed.union(["x", "y", "click_count", "mouse_button", "physical", "window_targeted"]),
      "dismiss": indexed, "set_value": indexed.union(["value", "text"]),
      "type_text": indexed.union(["text", "replace", "submit"]),
      "press_key": ["key", "require_key_window"], "paste": ["text", "format"],
      "scroll": indexed.union(["direction", "pages"]),
      "drag": ["from_x", "from_y", "to_x", "to_y"],
      "perform_secondary_action": indexed.union(["action"]),
      "select_text": indexed.union(["text", "prefix", "suffix", "selection_type"]),
      "select_option": indexed.union(["option"])
    ]
    guard let allowed = commands[command] else { return }
    let unknown = Set(arguments.keys).subtracting(target.union(allowed)).sorted()
    guard unknown.isEmpty else {
      throw PilotRuntimeError(code: "invalid_request", message: "Unknown arguments for \(command): \(unknown.joined(separator: ", ")).")
    }
    if command == "get_app_state" || command == "screenshot" { _ = try CaptureOptions(arguments) }
    if let scope = arguments["shortcutScope"], scope.stringValue.flatMap(MenuShortcut.Scope.init(rawValue:)) == nil {
      throw PilotRuntimeError(code: "invalid_request", message: "shortcutScope must be direct, all, or off.")
    }
    for key in ["replace", "submit", "physical", "window_targeted", "require_key_window", "includeScreenshot", "disableDiff"] {
      if let value = arguments[key], value.boolValue == nil {
        throw PilotRuntimeError(code: "invalid_request", message: "\(key) must be a boolean.")
      }
    }
    if arguments["require_key_window"]?.boolValue == true {
      guard let pid = arguments["pid"]?.intValue.flatMap(pid_t.init(exactly:)), pid > 0,
        arguments["accessibilityScope"] == nil || arguments["accessibilityScope"]?.stringValue == "application" else {
        throw PilotRuntimeError(code: "invalid_request", message: "require_key_window needs a pid and application scope.")
      }
    }
    if command == "click", arguments["window_targeted"]?.boolValue == true {
      let hasApp = ["app", "bundleIdentifier", "path"].contains {
        arguments[$0]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
      }
      let hasPID = arguments["pid"]?.intValue.flatMap(pid_t.init(exactly:)).map { $0 > 0 } == true
      guard (arguments["pid"] == nil ? hasApp : hasPID), let x = arguments["x"]?.numberValue, x.isFinite,
        let y = arguments["y"]?.numberValue, y.isFinite,
        arguments["physical"]?.boolValue != true,
        indexed.isDisjoint(with: arguments.keys),
        arguments["accessibilityScope"] == nil || arguments["accessibilityScope"]?.stringValue == "application",
        arguments["mouse_button"] == nil || arguments["mouse_button"]?.stringValue == "left",
        arguments["click_count"] == nil || arguments["click_count"]?.numberValue == 1 else {
        throw PilotRuntimeError(code: "invalid_request", message: "window_targeted requires an explicit app, finite x/y, application scope and one left click; physical input and element selectors are not allowed.")
      }
    }
    if command == "select_option", arguments["option"]?.stringValue?.isEmpty != false {
      throw PilotRuntimeError(code: "invalid_request", message: "select_option requires a nonempty option title.")
    }
    if let value = arguments["waitForText"], value.stringValue?.isEmpty != false {
      throw PilotRuntimeError(code: "invalid_request", message: "waitForText must be a nonempty string.")
    }
    if let value = arguments["timeoutMs"], value.intValue.map({ (1...15_000).contains($0) }) != true {
      throw PilotRuntimeError(code: "invalid_request", message: "timeoutMs must be an integer from 1 to 15000.")
    }
  }
}
