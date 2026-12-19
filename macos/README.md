# Computer Use macOS Pilot

Reusable macOS Accessibility helper for desktop products. It receives newline-delimited JSON on stdin and writes exactly one JSON response per input line to stdout.

Consumer release builds should download a versioned archive from the GitHub
release, verify its SHA-256 checksum, and run its bundled package-app.sh with
the consumer's app name, bundle identifier, icon, and output directory.
Consumers still own final signing and notarization.

This project is deliberately product-neutral: it does not expose MCP tools or own agent approval policy. A consumer owns the model-facing tool schema, starts this executable, packages the resulting app bundle, and signs that bundle with its own identity.

## Development

```bash
swift build
swift test
```

Build a locally signed helper bundle for permission testing:

```bash
scripts/build-app.sh \
  --app-name "Example Computer Use" \
  --bundle-identifier com.example.computer-use \
  --icon /absolute/path/icon.icns
```

Optional `--output /absolute/path` selects the output directory. The command prints the generated `.app` path.

For each release, update `macos/VERSION` and the helper’s `status` version
together. Increment the integer `CFBundleVersion` in `Bundle/Info.plist` once.
Both local and release bundles use the package’s numeric version for
`CFBundleShortVersionString`.

## Protocol

Every request has an `id`, `command`, and optional `arguments`. Every response repeats the `id` and has either `ok: true` with `result`, or `ok: false` with a stable structured error.

`status` reports the release version as `3.4.0`. This is diagnostic product
metadata, not a negotiated protocol version: a consumer ships the exact helper
binary and adapter it was built against as one release unit.

The public command surface is:

- `status`, `request_accessibility`, `request_screen_capture`
- `list_apps`, `list_windows`, `find_apps`, `launch_app`, `focus_app`
- `screenshot`
- `get_app_state`, `click`, `dismiss`, `type_text`, `set_value`, `select_option`, `scroll`
- `press_key`, `drag`, `perform_secondary_action`, `paste`, `select_text`

The helper is stateful. Consumers must reuse one process for an active Computer
Use session and terminate it when the session ends. Stable element identifiers,
hierarchy-diff baselines, post-action settling, and the cursor overlay all live
for that process lifetime.

Clicks use macOS Accessibility actions by default. `mouse_button` accepts
`left`, `right`, or `middle` (and `l`, `r`, or `m`). Consumers may pass
`physical: true` to synthesize a real foreground mouse click for a visible
control, such as an Electron/web control that accepts `AXPress` without acting.
Right and middle clicks are necessarily physical. Physical clicks and drags
require the target app to remain frontmost and unobstructed.

For a canvas, pass `window_targeted: true`, an explicit running app, its
`window_id` and absolute screen coordinates `x`, `y` in logical points.
This posts one left click directly to the window after the virtual cursor
arrives. It never falls back to physical input. Omit element targets and
`physical: true`. Hidden apps, minimized windows and attached sheets are
unsupported. The helper checks that the user's foreground app and key window
stay the same. For a background app, choose its current key window
(`is_key: true`). If the helper cannot confirm that window is ready, it
returns `window_focus_failed` without clicking.
A successful response has `dispatchAttempted: true` and
`verified: false`. Check the resulting state before continuing or retrying,
especially after `input_delivery_uncertain`.

Physical clicks move the real pointer smoothly to the target and leave it there
after clicking. Movement posts native mouse-move events, suppresses the virtual
cursor halo and stops before clicking if the target app loses focus.

The helper shows a click-through blue cursor halo so users can see Computer Use
activity. The virtual cursor moves to the target before clicks and targeted
scrolls. Travel takes 150–250 ms depending on distance, with no delay when
the cursor is already in place. The halo itself does not move the hardware pointer; an opted-in
physical click does. The halo lives for the helper process session. Consumers
own the inactivity timeout and end the session by terminating the helper.
Screenshots temporarily hide an existing halo during capture and restore it
afterward without triggering a new halo.

`status`, `request_accessibility`, `request_screen_capture`,
`find_apps`, and `launch_app` do not require Accessibility access. Inspection
and mutation commands do. Screenshot capture instead requires macOS Screen
Recording permission. Window screenshots additionally require Accessibility
access to resolve the exact selected window; full-screen capture does not.

### Window targeting

`list_windows` accepts an app selector and returns `app`, `success`, and
`windows`: entries with `window_id`, `title`, `frame`, `is_key`, and
`is_minimized`. IDs are positive integers local to this helper session, distinct
from element indexes and native screenshot window IDs. Listing does not change
the selected window. Window descriptions include `is_desktop: true` when
Accessibility identifies the desktop, whose ID can change as windows open.
`list_windows` reports `has_sheet` for directly attached sheets. If child
information is incomplete and no sheet was identified, the field is omitted.
Require explicit `false` before assuming the window is free of sheets.

Process IDs stay in structured app metadata. If a previously observed app
temporarily disappears from a process lookup, the helper rechecks once
and requires the same running instance. It never repeats an action or
substitutes another app with the same name.

For shortcuts that must stay on the current key window, pass
`require_key_window: true` to `press_key` with `pid` and `window_id`.
The helper rechecks the window and sheet state immediately before posting.
It won't request focus, unminimize the window, or redirect keys to a sheet.
Observe the result before continuing because posting does not confirm receipt.

`get_app_state`, window `screenshot`, `focus_app`, and all actions require
an explicit positive integer `window_id` from `list_windows`. Missing or malformed
IDs return `invalid_request` before any action occurs. There is no implicit
current-window or remembered-window fallback. After creating a new window, call
`list_windows` and explicitly select its ID.
A closed or foreign window returns `window_not_found`; it never falls back.

The control hierarchy, `window_id`, header, metadata, and screenshot refer to
the selected window. Menu shortcuts are app-wide.
Subtrees must belong to it. Diff baselines are separate per window. Capture
matches the window's title and bounds in ScreenCaptureKit; an ambiguous or missing
match returns a screenshot error rather than capturing a different window.
Read-only menu-bar inspection remains app-wide, needs no `window_id`, and omits
window screenshots. Menu actions still require `window_id` and select that
window before invoking the app-wide menu, since menu commands can affect it.
Discovery, app launch, permission checks, and full-screen screenshots do not
require a window ID.

AX element actions remain usable in the background. Cross-window element or
coordinate targets return `window_mismatch`. Keyboard input selects and verifies
the requested window's keyboard focus before delivery, returning
`window_focus_failed` if selection fails. Background keyboard targeting does not
raise the window. Physical
clicks, drags, and unindexed scrolling additionally activate the app.

An attached native sheet remains part of its parent `window_id`, including a
file picker's nested Go To sheet. Keyboard focus may belong to that sheet when
its AX parent/window relationship proves it belongs to the selected window.
A separately listed dialog window requires its own `window_id`; unrelated
windows and unverified sheet attachments do not satisfy the focus check.

`screenshot` accepts `scope: "window" | "screen"`. Window capture is the
default and accepts the standard optional app selector (`app`, `pid`, or the
frontmost application when omitted). Screen capture defaults to the main
display and accepts an optional positive `displayId`. Both modes return base64 image
data, pixel dimensions, scale factor, logical bounds, and target metadata.
For `screenshot` and `get_app_state`, use `imageFormat: "jpeg"` for smaller
previews or keep the lossless PNG default. Set `maxImageWidth` (320–16384
pixels) to downscale proportionally. Use the returned scale factor to map
pixels back to logical points.

`get_app_state` returns a coherent observation containing compact Accessibility
text and, by default, a target-window screenshot. A missing Screen Recording
permission does not fail Accessibility inspection: `screenshot` is `null` and
`screenshotError` explains why. Pass `includeScreenshot: false` to skip capture.

The first observation for an app, window, scope, subtree root, and traversal-budget
combination is a full hierarchy. Later observations are diffs by default:

- `+` means added.
- `~` means changed or moved.
- `Removed IDs:` lists removed element IDs as compact ranges.

If a diff would be larger than the full hierarchy, the helper returns a new
full baseline instead. Identical titles and descriptions are emitted only once.

Each result includes `stateKind`, `stateRevision`, and, for a diff,
`baseRevision`. Pass `disableDiff: true` to force a full hierarchy and establish
a new baseline. Pass `includeContextSnapshot: true` when a consumer needs the
current full text for transient model-context compaction; do not expose or
persist that duplicate field unnecessarily.

### Menu shortcuts

Application-window inspections include a compact `Shortcuts:` section for
enabled commands advertised by the app's menu bar. Each read checks the
current menu state without opening menus. Full states group commands by menu.
Diffs show only added (`+`) and removed (`-`) bindings. A renamed or remapped
command appears as a removal and an addition.

Pass `shortcutScope` to `get_app_state` to choose the coverage:

- `direct` (default) reads the commands in each top-level menu.
- `all` also traverses submenus, which may include personal bookmarks.
- `off` skips shortcut discovery.

Each mode has its own diff history. Subtree and menu-bar inspections skip
discovery. If the section would exceed `maxTextCharacters`, the hierarchy
takes priority. A shortcut describes the app's current menu context, which
may differ from the inspected window. Apps can update menus on opening or
handle additional keys without advertising them.

The helper omits common English Edit commands (including Paste and Match
Style), File → Print and Window → Minimize only when the menu, title and
shortcut agree. Hide, Hide Others and Quit also require the application
menu title to match the running app's name. Remapped commands and
unrecognized labels remain visible. With
`includeDebug: true`, `stateMetrics` includes `shortcutReadMs` and
`shortcutCount` (null when unavailable or skipped).

### Element identifiers

The leading number on each hierarchy line is a session-stable
`element_index`, not a traversal ordinal. Indexed actions resolve through the
latest in-process element registry and fail with `stale_element` when an element
is gone or belongs to another app. The helper never silently redirects a stale
index to a different control.

After a successful mutation, the next observation waits for bounded stability
of the selected window's AX descendants, including busy states (five seconds
by default). `waitForText` additionally requires matching AX text;
`timeoutMs` may be set from 1 to 15000. The returned `settling` metadata reports
timeouts. Stable AX state is evidence, not proof that the application completed
the intended operation; consumers must inspect the result.
Web-document `AXLoaded` and `AXLoadingProgress` participate in readiness, not
just `AXElementBusy`. Text conditions require a sustained match but do not
require unrelated text (such as countdowns) to stop changing. The wait budget
is checked during sampling; an individual macOS AX call can still overrun it.

To read a single control immediately, pass `rootElementIndex`, `maxDepth: 0`,
`includeScreenshot: false` and `disableDiff: true` without `waitForText`.
Check the returned value before continuing. The next full observation
still waits for the window to settle.

Compact text preserves short standalone facts (including prices and stock
status). It omits empty noninteractive groups and repeated labels. When a
list cell or its name advertises `actions=open`, use that line's
`element_index` with `perform_secondary_action` and `action: "open"`.
The parent row may have the same label without supporting the action.
For an open action, `verified: true` requires two matching reads in the
original process and window. The document must change to the target's
local file URL. If either URL is unavailable, inspect the resulting window.
For advertised secondary actions, macOS can return `-25204` or `-25205`
even when the UI changes. The helper reports a completed dispatch with
the raw code in `axError`. When `verified` is false, read the resulting UI
before deciding what to do next. Other errors still interrupt the action.
Never replay input automatically.

Pass the app selector and selected `window_id` to `type_text`, `press_key`, and
`paste`. Keyboard events are posted directly to that process after verifying
the selected window's keyboard focus, without raising the window;
keyboard typing stops if that window loses focus or the process exits during delivery.
`type_text` accepts an `element_index` or semantic selector to target an
editable control. With a target, `replace: true` selects its
existing text before typing; `submit: true` sends Return afterward. Targeted
keyboard typing stops if the editable control loses focus. Unknown command arguments
are rejected rather than silently ignored.
When the targeted editable is not already focused, the helper focuses it in the
background: the app is told it became active and receives a click on the
control, routed to its own event queue. The user's frontmost app, window order,
and pointer stay unchanged, and new text is appended after existing content
unless `replace` is set. Minimized windows are refused, and focus that does not
move returns an error before input. Untargeted text requires the selected window
to already hold the app's keyboard focus, on a text field; the result's `target`
names the control that received the text. The state's `Focused element` is the
control that receives keys, which can differ from a web page's own focused field
when the browser's address bar holds the keyboard.

File pickers work in background apps. Press `Super+Shift+g`, type the full path
into the Go To field with `type_text` (`replace` and `submit` work as usual),
then observe the selected filename and the enabled Open/Upload button before
pressing Return to confirm. The app you are using stays in front. A posted key
or typed-character count alone does not confirm that the app selected the file.

`type_text` types text as keystrokes, which background apps accept silently;
they usually reject a synthetic paste with a system beep. Tabs and newlines send
Tab and Return. The selected window and targeted control are verified before
typing and before an optional Return. Results report `charactersTyped`.
An empty string inserts nothing; `replace` and `submit` still apply.
Consumers can use `set_value` for ordinary settable controls; it returns the
control's new `value`, moves sliders that ignore direct writes one step at a
time, and fails when the value did not change. `select_option`
chooses a pop-up button's option by its title, in native apps and web pages,
and returns `value` and `previousValue`. A labeled web `<select>` is set without
showing anything; otherwise the menu opens for an instant and the matching item
is pressed, while the app you are using stays in front. An unknown title fails
with `option_not_found`, keeps the previous option, and lists the choices.
Reading one pop-up button with `get_app_state` and `rootElementIndex` lists its
choices on its line (`options=Refund|Apology|Other`); a full observation never
opens menus.

Actions on an element return it as `target`, with its `role`, `title`, and
`description`; `get_app_state` with `rootElementIndex` returns the inspected
element the same way, with its `index`.

`press_key` accepts a key or `+`-separated chord using X keysym-style names,
for example `Return`, `Control_L+a`, or `Super_L+v`. Common aliases such as
`Ctrl`, `Shift`, `Alt`, `Option`, `Command`, and `Cmd` are accepted.
For a single unmodified character, the helper uses the current keyboard layout
to choose a virtual key and any required modifiers. It prefers the main keyboard
over the numeric keypad and preserves literal Unicode for unmapped characters.

`drag` accepts `from_x`, `from_y`, `to_x`, and `to_y` in macOS global logical
screen coordinates. `perform_secondary_action` accepts an action advertised on
the element in the latest state. `paste` inserts formatted `md` or `html` (or plain
`text`) with the system paste command, which apps usually accept only while in
the foreground. It snapshots every pasteboard item and format first, returning
`clipboard_snapshot_failed` before replacing anything it cannot read, and
restores the snapshot only if nothing else changed the pasteboard meanwhile; a
failed restore returns `clipboard_restore_failed`. `select_text` selects an exact match in
an indexed editable element, with optional `prefix`, `suffix`, and
`selection_type` (`text`, `cursor_before`, or `cursor_after`).

## Consumer contract

Consumers must:

1. Gate inspection and mutation behind an explicit user-granted Accessibility status.
2. Enforce their own action approval policy and model-facing size limits.
3. Bundle the helper under their own product name, icon, bundle ID, and signing identity.
4. Never parse diagnostics from stdout; it is protocol-only.
5. Keep the helper process alive for the complete Computer Use session.
