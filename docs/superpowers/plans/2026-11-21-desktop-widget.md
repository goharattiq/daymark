# Daymark Desktop Widget Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a small macOS desktop widget that shows today's hours against the goal and the estimated time the goal will be reached.

**Architecture:** Daymark writes a small `widget.json` snapshot next to `history.js` whenever it renders, and asks WidgetKit to reload. A sandboxed WidgetKit extension, bundled inside `Daymark.app`, reads that file through a read-only folder entitlement and draws it. A shared `snapshot.swift` holds the file format and every display decision. It is compiled into both binaries and covered by the `--test` self-check.

**Tech Stack:** Swift 6.2 via `swiftc` (no Xcode project), SwiftUI, WidgetKit, AppKit, `codesign` (ad-hoc or `SIGN_ID`), `lsregister` and `pluginkit`.

**Spec:** `docs/superpowers/specs/2026-11-21-desktop-widget-design.md`

## Global Constraints

- **Deployment targets:** the app compiles with `-target "$(uname -m)-apple-macos12.0"`. The widget compiles with `-target "$(uname -m)-apple-macos14.0"`, and its `LSMinimumSystemVersion` is `14.0`.
- **No new dependencies.** Only system frameworks and `swiftc`.
- **Data location:** all data lives in `~/Library/Application Support/Screen Time Bar/`. Never write inside the signed `.app`. Keep the folder name and the `window.HISTORY = ` prefix.
- **Widget scope:** `.systemSmall` only. No buttons. It shows the last known hours with an "as of" time and never counts forward.
- **Identifiers:**

  | Item | Value |
  |---|---|
  | Widget kind | `DaymarkToday` |
  | Extension bundle ID | `com.goharattiq.screentimebar.widget` (the app is `com.goharattiq.screentimebar`) |
  | Bundle | `Contents/PlugIns/DaymarkWidget.appex` |
  | Executable | `DaymarkWidget` |
  | Snapshot file | `widget.json` |
  | URL | `daymark://dashboard` |

- **Copy (exact strings):**
  - `Goal around <t>`
  - `Estimate after 30 min`
  - `Not on pace for <g>h today`
  - `Goal reached ✓`
  - `Paused since <t>`
  - `Leave day, not counted`
  - `Daymark hasn't updated today`
  - `as of <t>`

  Times use the menu's `"h:mm a"` format. A problem line is the menu's issue title, for example `Daymark can't read Screen Time`.
- **Colours:**
  - Ring: blue, `0x2a78d6` light and `0x3987e5` dark.
  - Ring once the goal is reached: `0x0ca30c`.
  - "Goal reached" text: `0x006300` light and `0x4cd04c` dark.
  - Other small text: `.secondary`.

  Status is never shown by colour alone.
- **Commits:** Conventional Commits (`feat(widget): …`, `build: …`, `docs: …`), each ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

- **Missing or half-written `widget.json`** (first install, or a read during a write). The widget should show the "hasn't updated today" face, not a blank placeholder or a crash. Tested in Task 1 (`decodeSnapshot` of garbage, then `face(nil, …)`).
- **Past the goal (9h of 8h).** The ring should be full and green, read "Goal reached ✓", and show a percentage over 100. Tested in Task 1.
- **Goal changed mid-day in the dashboard.** The widget should reload at once with the new goal, not wait for the throttle. Tested in Task 1 (`needsReload` on a `goalHours` change).
- **A CSV export failure.** It's a problem in the menu, but the widget isn't about exports, so it must not show it. Tested in Task 2 (`widgetProblem`).
- **Leave day and paused at the same time.** Leave wins, because the day isn't counted at all. Tested in Task 1.

---

### Task 1: Shared snapshot format and widget face

**Files:**
- Create: `snapshot.swift`
- Modify: `main.swift`
  - move `keyFmt` (lines 92-97) and `hm` (lines 202-205) into `snapshot.swift` unchanged
  - add checks to `selfTest()` (before `print("ok")`)
- Modify: `build.sh:12` (compile `main.swift snapshot.swift`)
- Modify: `README.md` ("Self-check only" command and Project Layout)
- Also commit: `docs/superpowers/specs/2026-11-21-desktop-widget-design.md` and this plan

**Interfaces:**
- Produces (in `snapshot.swift`, Foundation only, no AppKit):
  - `let widgetKind = "DaymarkToday"`
  - `let snapshotFile = "widget.json"`
  - `let keyFmt: DateFormatter` (moved)
  - `func hm(_ secs: Double) -> String` (moved)
  - The snapshot format:

    ```swift
    struct Snapshot: Codable, Equatable {
        var day: String        // "yyyy-MM-dd" (keyFmt) the figures belong to
        var secs: Double       // today's counted seconds
        var goalHours: Int
        var finish: Double?    // projected finish, epoch seconds; nil = no estimate yet
        var pausedAt: Double?  // epoch seconds, set while paused
        var leave: Bool
        var problem: String?   // why Daymark can't update, in the menu's words
        var asOf: Double?      // last successful Screen Time read, epoch seconds
    }
    ```

  - What the widget draws:

    ```swift
    struct Face: Equatable {
        var hours: String   // "5h 07m"; "Leave" on a leave day; "0h 00m" when stale
        var goal: String    // "of 8h"; "" on leave or with no snapshot
        var frac: Double?   // secs / goal, may exceed 1; nil = no ring (leave)
        var done: Bool      // goal reached: green ring
        var line: String    // the status line
        var asOf: String?   // "as of 2:31 PM"; nil when stale or never read
        var spoken: String  // VoiceOver label
    }
    ```

  - `func decodeSnapshot(_ data: Data) -> Snapshot?`
  - `func face(_ s: Snapshot?, now: Date, time: (Date) -> String) -> Face`
  - `func needsReload(_ old: Snapshot?, _ new: Snapshot, lastReload: Date?, now: Date) -> Bool`

- [ ] **Step 1: Write the failing checks in `selfTest()`**

```swift
// widget snapshot and face. t(1, h, m) is 1 Oct 2026; tf formats like the menu but fixed to en_US
let tf: (Date) -> String = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h:mm a"; return f.string(from: $0) }
let now = t(1, 14, 31), ep = { (d: Date) in d.timeIntervalSince1970 }
let base = Snapshot(day: "2026-10-01", secs: 5 * 3600 + 7 * 60, goalHours: 8, finish: ep(t(1, 17, 40)), pausedAt: nil, leave: false, problem: nil, asOf: ep(now))
check(decodeSnapshot(try! JSONEncoder().encode(base)) == base && decodeSnapshot(Data("{\"day\":".utf8)) == nil, "snapshot round-trip, garbage is nil")
let fc = face(base, now: now, time: tf)
check(fc == Face(hours: "5h 07m", goal: "of 8h", frac: (5 * 3600 + 7 * 60) / 28800.0, done: false, line: "Goal around 5:40 PM", asOf: "as of 2:31 PM",
                 spoken: "5 hours 7 minutes of 8 hours. Goal around 5:40 PM. As of 2:31 PM."), "on pace face \(fc)")
var sn = base
sn.finish = nil; check(face(sn, now: now, time: tf).line == "Estimate after 30 min", "no estimate yet")
sn.finish = ep(t(2, 0, 30)); check(face(sn, now: now, time: tf).line == "Not on pace for 8h today", "estimate after midnight")
sn = base; sn.secs = 9 * 3600
let over = face(sn, now: now, time: tf)
check(over.done && over.line == "Goal reached ✓" && over.frac! > 1, "past the goal")
sn = base; sn.pausedAt = ep(t(1, 13, 10)); check(face(sn, now: now, time: tf).line == "Paused since 1:10 PM", "paused")
sn.leave = true
let lv = face(sn, now: now, time: tf)
check(lv.hours == "Leave" && lv.goal == "" && lv.frac == nil && lv.line == "Leave day, not counted", "leave beats paused, no ring")
sn = base; sn.day = "2026-09-30"
let st = face(sn, now: now, time: tf)
check(st.hours == "0h 00m" && st.frac == 0 && st.line == "Daymark hasn't updated today" && st.asOf == nil, "yesterday's hours never shown as today's")
check(face(nil, now: now, time: tf) == Face(hours: "0h 00m", goal: "", frac: 0, done: false, line: "Daymark hasn't updated today", asOf: nil,
                                             spoken: "0 hours 0 minutes. Daymark hasn't updated today."), "no snapshot")
sn = base; sn.problem = "Daymark can't read Screen Time"
check(face(sn, now: now, time: tf).line == "Daymark can't read Screen Time" && face(sn, now: now, time: tf).hours == "5h 07m", "problem keeps today's hours")
sn.day = "2026-09-30"; check(face(sn, now: now, time: tf).line == "Daymark can't read Screen Time", "problem beats stale")
// reloads: state changes at once, figures at most every 5 minutes
var nx = base; nx.secs += 60; nx.asOf = ep(now) + 60
check(needsReload(nil, base, lastReload: nil, now: now) && !needsReload(base, base, lastReload: now, now: now), "first reload, no change")
check(!needsReload(base, nx, lastReload: now, now: now.addingTimeInterval(299)) && needsReload(base, nx, lastReload: now, now: now.addingTimeInterval(300)), "figures throttled to 5 min")
let changes: [(inout Snapshot) -> Void] = [{ $0.goalHours = 7 }, { $0.pausedAt = 1 }, { $0.leave = true }, { $0.problem = "x" }, { $0.day = "2026-10-02" }, { $0.secs = 8 * 3600 }]
for change in changes {
    var c = base; change(&c)
    check(needsReload(base, c, lastReload: now, now: now.addingTimeInterval(1)), "state change reloads at once: \(c)")
}
```

- [ ] **Step 2: Run the self-check to verify it fails**

Run: `swiftc -O -target "$(uname -m)-apple-macos12.0" main.swift -o "$TMPDIR/Daymark" && "$TMPDIR/Daymark" --test`
Expected: compile error, `cannot find 'Snapshot' in scope`.

- [ ] **Step 3: Create `snapshot.swift` with the Interfaces above, and move `keyFmt` and `hm` into it**

`face` decides in this order, first match wins:
1. No snapshot.
2. `problem`. Shows today's hours only if `day` is today.
3. `day` isn't `keyFmt(now)`: the stale face.
4. `leave`.
5. `pausedAt`.
6. `secs >= goal`.
7. `finish == nil`.
8. `keyFmt(finish) != day`.
9. On pace.

`spoken` is these parts joined by `". "` and ended with `"."`:
- `"<H> hours <M> minutes"`, plus `" of <g> hours"` when there's a snapshot. Left out on a leave day.
- The line.
- `"As of <t>"`.

`needsReload`:
- Returns `true` when `old` is nil, or when `day`, `goalHours`, `pausedAt`, `leave` or `problem` differ, or when `secs >= goal` flips.
- Returns `false` when `old == new`.
- Otherwise returns `true` only if `lastReload` is nil or at least 300 s ago.

- [ ] **Step 4: Point the app's compile line at both files**

`build.sh:12` becomes `swiftc -O -target "$(uname -m)-apple-macos12.0" main.swift snapshot.swift -o "$TMP/Daymark"`. Change the README's "Self-check only" block to `swiftc -O main.swift snapshot.swift -o /tmp/Daymark`, and add a `snapshot.swift` row to Project Layout: "The widget snapshot format and what the widget shows, compiled into the app and the widget."

- [ ] **Step 5: Run the self-check to verify it passes**

Run: `swiftc -O -target "$(uname -m)-apple-macos12.0" main.swift snapshot.swift -o "$TMPDIR/Daymark" && "$TMPDIR/Daymark" --test`
Expected: `ok`

- [ ] **Step 6: Commit**

```bash
git add snapshot.swift main.swift build.sh README.md docs/superpowers/specs/2026-11-21-desktop-widget-design.md docs/superpowers/plans/2026-11-21-desktop-widget.md
git commit -m "feat(widget): add the shared snapshot format and what the widget shows"
```

---

### Task 2: Daymark writes the snapshot and opens the dashboard from a link

**Files:**
- Modify: `main.swift`
  - `import WidgetKit`
  - `widgetProblem` next to `fixFor`
  - Controller state, near line 1812
  - a call at the end of `render()`, line 2128
  - `application(_:open:)` next to `applicationShouldHandleReopen`, line 2251
  - checks in `selfTest()`
- Modify: `build.sh` (app `Info.plist`: add `CFBundleURLTypes`)

**Interfaces:**
- Consumes: `Snapshot`, `snapshotFile`, `widgetKind`, `needsReload`, `keyFmt` from Task 1. Also `projectedFinish`, `issue()`, `fixFor`, `todaySpan` and `todayPaused`, which already exist.
- Produces:
  - `func widgetProblem(_ i: Issue?) -> String?`: the issue's title when `i.stale` is true, otherwise nil. `stale` already exists, and is false only for a failed export.
  - `Controller.snapshot(now: Date) -> Snapshot`
  - `Controller.publishSnapshot(now: Date)`: writes `dataDir + "/" + snapshotFile` atomically when the snapshot changed, and calls `WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)` when `needsReload` says so. It keeps `lastSnapshot: Snapshot?` and `lastReload: Date?`. It writes even while `loadError != nil`: `widget.json` isn't `history.js`, and the widget should then say "Daymark can't open its history".

- [ ] **Step 1: Write the failing check in `selfTest()`**

```swift
check(widgetProblem(nil) == nil && widgetProblem(Issue(title: "Daymark can't read Screen Time", detail: "", fix: .fullDiskAccess)) == "Daymark can't read Screen Time"
      && widgetProblem(Issue(title: "The CSV wasn't saved", detail: "", fix: .export)) == nil, "export failures stay off the widget")
```

- [ ] **Step 2: Run the self-check to verify it fails**

Run: `swiftc -O -target "$(uname -m)-apple-macos12.0" main.swift snapshot.swift -o "$TMPDIR/Daymark" && "$TMPDIR/Daymark" --test`
Expected: compile error, `cannot find 'widgetProblem' in scope`.

- [ ] **Step 3: Implement `widgetProblem`, `snapshot(now:)` and `publishSnapshot(now:)`, and call `publishSnapshot(now: now)` at the end of `render()`**

`snapshot(now:)` fills in the fields like this:

| Field | Value |
|---|---|
| `day` | `keyFmt(now)` |
| `secs` | `store.days[day]` |
| `goalHours` | `store.config.goalHours` |
| `finish` | `projectedFinish(secs:goal:span: todaySpan, paused: todayPaused)` as epoch seconds |
| `pausedAt` | `store.pausedAt` |
| `leave` | whether `store.leave` contains `day` |
| `problem` | `widgetProblem(issue())` |
| `asOf` | `lastRead` as epoch seconds |

Use `JSONEncoder` with `.sortedKeys`, and `write(to:options: .atomic)`.

- [ ] **Step 4: Open the dashboard from `daymark://dashboard`**

Add `func application(_ application: NSApplication, open urls: [URL])` to `Controller`. It calls `openDashboard()` when any URL has the scheme `daymark`. In `build.sh`, add this to the app's `Info.plist`:

```xml
<key>CFBundleURLTypes</key>
<array><dict><key>CFBundleURLName</key><string>Daymark</string><key>CFBundleURLSchemes</key><array><string>daymark</string></array></dict></array>
```

- [ ] **Step 5: Run the self-check, build, and check the snapshot against the menu**

Run: `swiftc -O -target "$(uname -m)-apple-macos12.0" main.swift snapshot.swift -o "$TMPDIR/Daymark" && "$TMPDIR/Daymark" --test`
Expected: `ok`

Run: `sh build.sh && open ~/Applications/Daymark.app && sleep 5 && cat "$HOME/Library/Application Support/Screen Time Bar/widget.json"`
Expected:
- The JSON has today's `day`.
- `secs` matches the hours in the menu bar.
- `goalHours` matches the goal.
- `asOf` is within the last minute.

Run: `open daymark://dashboard`
Expected: the dashboard window opens. Then quit Daymark and run it again: a fresh launch from the link also opens it.

- [ ] **Step 6: Commit**

```bash
git add main.swift build.sh
git commit -m "feat(widget): write today's snapshot for the widget and open the dashboard from daymark:// links"
```

---

### Task 3: The widget extension, bundled and registered by build.sh

**Files:**
- Create: `widget.swift`
- Modify: `build.sh`
  - compile, bundle, sign and register the extension
  - extension `Info.plist` and entitlements written by heredoc into `$TMP`
- Modify: `README.md`
  - a "🧩 Desktop widget" section after the dashboard section
  - a "Widget isn't in the gallery" troubleshooting row
  - a `widget.swift` row in Project Layout
  - WidgetKit in the Tech table

**Interfaces:**
- Consumes: `Snapshot`, `Face`, `face`, `decodeSnapshot`, `snapshotFile`, `widgetKind` from Task 1, and the `daymark://dashboard` link from Task 2.
- Produces:
  - `@main struct DaymarkWidget: Widget` (kind `widgetKind`)
  - a `TimelineProvider` whose entry carries a `Face`
  - nothing that other tasks use

- [ ] **Step 1: Write `widget.swift`**

- **Reading the file:** read `realHome() + "/Library/Application Support/Screen Time Bar/" + snapshotFile`. `realHome()` uses `getpwuid(getuid())`, because inside the sandbox `NSHomeDirectory()` is the container. Pass what you read through `decodeSnapshot`.
- **Timeline:** two entries, one for now and one at the next midnight. Each entry's `Face` is computed with that entry's date. The refresh policy is `.after(now + 900)`. `placeholder` uses a fixed sample: 5h 07m of 8h, "Goal around 5:40 PM".
- **Layout:**
  - Top row: "Today" on the left, and a ring with its percentage on the right. The percentage is `Int((frac * 100).rounded())`. There's no ring when `frac` is nil.
  - Below it: `hours` (large, rounded, monospaced digits), then `goal`.
  - At the bottom: `line`, with the green ink and a check mark when `done`, otherwise secondary. Under it, `asOf` in secondary.
  - Pick colours with `@Environment(\.colorScheme)` from the Global Constraints values.
- **Modifiers:** `.containerBackground(.fill.tertiary, for: .widget)`, `.widgetURL(URL(string: "daymark://dashboard"))`, `.accessibilityElement(children: .ignore)`, `.accessibilityLabel(face.spoken)`.
- **Configuration:** `.configurationDisplayName("Daymark")`, `.description("Today's hours and when you'll reach your goal.")`, `.supportedFamilies([.systemSmall])`.

- [ ] **Step 2: Add the extension to `build.sh`**

After the app compile and `--test`:
- Compile: `swiftc -O -target "$(uname -m)-apple-macos14.0" -parse-as-library -application-extension -Xlinker -e -Xlinker _NSExtensionMain widget.swift snapshot.swift -o "$TMP/DaymarkWidget"`. Without `-e _NSExtensionMain` the extension crashes on launch inside ExtensionFoundation; the spike hit this.
- Bundle it into `$APP/Contents/PlugIns/DaymarkWidget.appex/Contents/MacOS/`.
- The extension's `Info.plist` sets:

  | Key | Value |
  |---|---|
  | `CFBundleIdentifier` | `com.goharattiq.screentimebar.widget` |
  | `CFBundleExecutable` | `DaymarkWidget` |
  | `CFBundleName` | `DaymarkWidget` |
  | `CFBundleDisplayName` | `Daymark` |
  | `CFBundlePackageType` | `XPC!` |
  | `CFBundleShortVersionString` and `CFBundleVersion` | the app's values |
  | `CFBundleSupportedPlatforms` | `[MacOSX]` |
  | `LSMinimumSystemVersion` | `14.0` |
  | `NSExtension` | `{NSExtensionPointIdentifier: com.apple.widgetkit-extension}` |

- Entitlements:
  - `com.apple.security.app-sandbox`: `true`
  - `com.apple.security.temporary-exception.files.home-relative-path.read-only`: `["/Library/Application Support/Screen Time Bar/"]`
- Signing: replace the single `codesign` line with `codesign --force -s "${SIGN_ID:--}" --entitlements "$TMP/widget.entitlements" "$APP/Contents/PlugIns/DaymarkWidget.appex"`, then the existing app `codesign`, without `--deep`.
- Registering: add `/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"` and `pluginkit -a "$APP/Contents/PlugIns/DaymarkWidget.appex"`.

- [ ] **Step 3: Build and verify the bundle**

Run: `sh build.sh`
Expected: `ok` from the self-check, then `Built: …/Daymark.app`.

Run: `codesign -d --entitlements :- ~/Applications/Daymark.app/Contents/PlugIns/DaymarkWidget.appex | plutil -p - && pluginkit -m -p com.apple.widgetkit-extension | grep screentimebar`
Expected: both entitlement keys are printed, and `com.goharattiq.screentimebar.widget(1.2)` is listed.

Run: `~/Applications/Daymark.app/Contents/PlugIns/DaymarkWidget.appex/Contents/MacOS/DaymarkWidget`
Expected: `An XPC Service cannot be run directly.` This proves the extension entry point is linked.

- [ ] **Step 4: Verify in the real gallery** (needs the user: the desktop context menu can't be driven in the background)

Open Daymark. Then: right-click the desktop → Edit Widgets… → search "Daymark" → add the small widget.

Expected:
- The hours and goal match the menu.
- The status line matches the menu's estimate.
- "as of" is a recent time.
- Clicking the widget opens the dashboard.
- `ls ~/Library/Logs/DiagnosticReports | grep DaymarkWidget` prints nothing.

Then run `sh build.sh` again and reopen Daymark. Expected: the widget on the desktop still works after the rebuild.

- [ ] **Step 5: Update the README**

The Desktop widget section says:
- what the widget shows
- how to add it (Edit Widgets, search Daymark)
- that it needs macOS 14 or later
- that it updates about every 15 minutes with an "as of" time, while the menu bar stays live

The troubleshooting row: if the widget isn't in the gallery, open Daymark once, wait a few seconds, then search again. After a rebuild, run `sh build.sh` to re-register it.

- [ ] **Step 6: Commit**

```bash
git add widget.swift build.sh README.md
git commit -m "feat(widget): add a small desktop widget with today's hours and finish estimate"
```
