import Foundation

struct AccessibilityStateRow: Equatable, Sendable {
  let elementIndex: Int
  let line: String
  let parentElementIndex: Int?
  let siblingIndex: Int
}

struct AccessibilityStateRender: Equatable, Sendable {
  let baseRevision: Int?
  let fullText: String
  let kind: String
  let revision: Int
  let text: String
}

@MainActor
final class AccessibilityStateHistory {
  private struct Baseline {
    let revision: Int
    let rows: [AccessibilityStateRow]
    let shortcuts: [MenuShortcut]?
  }

  private var baselines: [String: Baseline] = [:]
  private var nextRevision = 1

  func render(
    key: String,
    header: [String],
    rows: [AccessibilityStateRow],
    footer: [String],
    disableDiff: Bool,
    maxTextCharacters: Int? = nil,
    shortcuts: [MenuShortcut]? = nil
  ) -> AccessibilityStateRender {
    let revision = nextRevision
    nextRevision += 1
    var fullText = (header + rows.map(\.line) + footer).joined(separator: "\n")
    var included = shortcuts
    if let shortcuts, !shortcuts.isEmpty {
      let section = "\nShortcuts:\n" + MenuShortcut.lines(shortcuts).joined(separator: "\n")
      if let maxTextCharacters, fullText.count + section.count > maxTextCharacters {
        included = nil
      } else {
        fullText += section
      }
    }
    let previous = baselines[key]

    // A caller that did not receive a complete baseline cannot interpret a
    // later diff safely. Keep returning full states until the chosen budget can
    // hold one complete hierarchy.
    if let maxTextCharacters, fullText.count > maxTextCharacters {
      baselines.removeValue(forKey: key)
      return AccessibilityStateRender(
        baseRevision: nil,
        fullText: fullText,
        kind: "full",
        revision: revision,
        text: fullText
      )
    }
    baselines[key] = Baseline(revision: revision, rows: rows, shortcuts: included)

    guard !disableDiff, let previous else {
      return AccessibilityStateRender(
        baseRevision: nil,
        fullText: fullText,
        kind: "full",
        revision: revision,
        text: fullText
      )
    }

    let oldByID = previous.rows.reduce(into: [Int: AccessibilityStateRow]()) { result, row in
      result[row.elementIndex] = row
    }
    let newByID = rows.reduce(into: [Int: AccessibilityStateRow]()) { result, row in
      result[row.elementIndex] = row
    }
    var changes: [String] = []

    let removedIDs = Set(previous.rows.filter { newByID[$0.elementIndex] == nil }.map(\.elementIndex)).sorted()
    if !removedIDs.isEmpty { changes.append("Removed IDs: \(compactIDRanges(removedIDs))") }
    let changedIDs = Set(rows.compactMap { row -> Int? in
      guard let old = oldByID[row.elementIndex] else { return row.elementIndex }
      return old.line != row.line
        || old.parentElementIndex != row.parentElementIndex
        || old.siblingIndex != row.siblingIndex ? row.elementIndex : nil
    })
    // Preserve structural context, not inferred task relevance. Ancestors are
    // emitted once, in tree order, and never presented as changed controls.
    var contextIDs: Set<Int> = []
    for id in changedIDs {
      var parent = newByID[id]?.parentElementIndex
      var visited: Set<Int> = [id]
      while let parentID = parent, visited.insert(parentID).inserted,
        let ancestor = newByID[parentID] {
        contextIDs.insert(parentID)
        parent = ancestor.parentElementIndex
      }
    }
    var emittedCurrentIDs: Set<Int> = []
    for row in rows {
      guard emittedCurrentIDs.insert(row.elementIndex).inserted else { continue }
      guard let old = oldByID[row.elementIndex] else {
        changes.append("+ \(row.line)")
        continue
      }
      if old.line != row.line
        || old.parentElementIndex != row.parentElementIndex
        || old.siblingIndex != row.siblingIndex {
        changes.append("~ \(row.line)")
      } else if contextIDs.contains(row.elementIndex) {
        changes.append("= \(row.line)")
      }
    }

    var shortcutChanges: [String] = []
    if let included {
      let old = previous.shortcuts ?? []
      let before = Set(old), after = Set(included)
      if before != after {
        shortcutChanges.append("Shortcuts:")
        shortcutChanges += MenuShortcut.lines(old.filter { !after.contains($0) }, prefix: "- ")
        shortcutChanges += MenuShortcut.lines(included.filter { !before.contains($0) }, prefix: "+ ")
      }
    } else if previous.shortcuts?.isEmpty == false {
      shortcutChanges.append("Shortcuts unavailable")
    }
    let diffHeader = [
      "Computer Use Accessibility diff revision \(revision) from \(previous.revision)",
      "Prefixes: + added, ~ changed or moved, = unchanged ancestor context. Removed IDs are no longer actionable."
    ]
    let unchanged = changes.isEmpty && shortcutChanges.isEmpty
    let body = unchanged ? ["(no accessibility changes)"] : changes
    let diffText = (diffHeader + body + footer + shortcutChanges).joined(separator: "\n")

    if !changes.isEmpty && diffText.count > fullText.count {
      return AccessibilityStateRender(baseRevision: nil, fullText: fullText, kind: "full", revision: revision, text: fullText)
    }

    return AccessibilityStateRender(
      baseRevision: previous.revision,
      fullText: fullText,
      kind: "diff",
      revision: revision,
      text: diffText
    )
  }

  func reset() {
    baselines.removeAll()
  }

  private func compactIDRanges(_ ids: [Int]) -> String {
    var ranges: [String] = []
    var start = ids[0]
    var end = start
    for id in ids.dropFirst() {
      if id == end + 1 { end = id; continue }
      ranges.append(start == end ? "\(start)" : "\(start)-\(end)")
      start = id
      end = id
    }
    ranges.append(start == end ? "\(start)" : "\(start)-\(end)")
    return ranges.joined(separator: ", ")
  }
}
