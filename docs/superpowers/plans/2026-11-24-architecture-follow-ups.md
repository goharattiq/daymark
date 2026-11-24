# Daymark Architecture Follow-ups Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Act on the four next steps from the architecture review: split `main.swift` into files, recognise errors by type rather than by wording, make day and hour bucketing follow the current timezone, and take the Screen Time read off the main thread.

**Architecture:** Task 1 moves code into `app/` without changing any of it, so the later tasks edit small files. Task 2 swaps the string `lastError` for a typed `AppError` and detects missing Full Disk Access with an `open(2)` errno check. Task 3 replaces the launch-time `cal` and `keyFmt` with values that read the current calendar each time. Task 4 adds a pure `summarize` step and runs read + summarize on a serial background queue, with the merge, saving and UI work staying on the main thread.

**Tech Stack:** Swift via `swiftc` (no Xcode project), AppKit, SwiftUI, Foundation, Dispatch. The `--test` self-check is the test runner.

**Spec:** The architecture review at https://claude.ai/artifact/XpUkKjP2kTrpkTjB1RdJiy ("Suggested next steps" and "Risks"). Reviewed at commit `16c631f`.

## Global Constraints

- **macOS 12 is the floor.** The app compiles with `-target "$(uname -m)-apple-macos12.0"`. Put newer APIs behind `#available`.
- **No new dependencies.** System frameworks and `swiftc` only.
- **Data rules stay as they are:** totals only grow, a partial day never overwrites detail, pauses are cut before aggregating, nothing is written inside the signed `.app`, and the `Screen Time Bar` folder and the `window.HISTORY = ` prefix stay.
- **Saving happens only on the main thread.** `saveStore` and `saveRender` are never called from the background queue (Task 4).
- **The self-check must not touch UserNotifications.** The bare binary has no bundle.
- **Self-check command** (every task's test step uses it):
  ```bash
  swiftc -O -target "$(uname -m)-apple-macos12.0" app/*.swift snapshot.swift -o /tmp/Daymark && /tmp/Daymark --test
  ```
  Expected last line: `ok`. A failing `check` stops with `Fatal error: FAIL: <message>`. Before Task 1 lands, use `main.swift snapshot.swift` in place of `app/*.swift`.
- **Full build:** `sh build.sh` must end with `Built: ~/Applications/Daymark.app` (expanded path).
- **User-facing wording:** the issue titles stay exactly `Daymark can't read Screen Time`, `Daymark couldn't update`, `The CSV wasn't saved` and `Daymark can't open its history`, because the widget shows the title as its problem line.
- **Commits:** Conventional Commits, as in the existing history (`refactor:`, `fix:`, `build:`, `docs:`), each ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **Pausing while a background read is in flight.** The result was cut with the old pause list, and merge keeps the larger total, so applying it would count time after the pause for good. Expected: that result is thrown away and the read runs again. Task 4, Step 6 checks this by hand.
2. **First launch without Full Disk Access.** Expected: the ⚠ status item and the `Open Full Disk Access settings` fix, not `Try again`. Task 2 tests `accessFailure` against an unreadable file, and Step 7 checks the real app.
3. **"Database is locked" or a missing database.** Expected: `Try again`, never the Full Disk Access fix. Task 2, Step 1 pins this.
4. **Midnight while the app is running in a timezone other than the one it launched in.** Expected: today's key and the hour buckets follow the zone in effect now. Task 3, Step 1 pins this.
5. **Changing timezone re-buckets the last 7 days.** Merge keeps the larger total per day, so time near midnight can end up counted on two days. This plan doesn't fix it. Expected: the README says so (Task 3, Step 6), so the behaviour is documented rather than a surprise.

---

### Task 1: Split `main.swift` into files under `app/`

A pure move: no declaration changes, no renames. Declarations are moved whole, at the `// MARK:` boundaries.

**Files:**
- Create: `app/model.swift`, `app/pipeline.swift`, `app/figures.swift`, `app/selftest.swift`, `app/look.swift`, `app/menu-header.swift`, `app/issues.swift`, `app/dashboard-parts.swift`, `app/dashboard.swift`, `app/controller.swift`
- Move: `main.swift` → `app/main.swift` (with `git mv`, then cut down to the entry point)
- Modify: `build.sh:14` (the `swiftc` line), `README.md:198` (self-check command), `README.md:283-292` (Project Layout table)

**Interfaces:**
- Consumes: nothing.
- Produces: the file map below. Later tasks name these files.

| File | Takes from `main.swift` (at 16c631f) | Imports |
|---|---|---|
| `app/model.swift` | Constants (lines 6–18: `brandName` … `Failure`) and `// MARK: - Model` (`Detail`, `Config`, `Pause`, `Store`, `loadStore`, `saveStore`) | Foundation |
| `app/pipeline.swift` | `// MARK: - Data pipeline` (`Seg` … `projectedFinish`) and `// MARK: - Break reminders` (`Block`, `breakTick`) | Foundation |
| `app/figures.swift` | `// MARK: - Dashboard figures` (`isWeekend` … `dashData`) | Foundation |
| `app/selftest.swift` | `// MARK: - Self-check` (`selfTest`) | AppKit |
| `app/look.swift` | `// MARK: - Look` (`rgb` … `writeIconset`) | AppKit, SwiftUI |
| `app/menu-header.swift` | `// MARK: - Menu header` (`DayBar` … `HeaderView`) | AppKit, SwiftUI |
| `app/issues.swift` | `Issue`, `Fix`, `fdaURL`, `notificationsURL`, `exportFailed`, `needsFullDiskAccess`, `fixFor`, `widgetProblem`, `sentence` | Foundation |
| `app/dashboard-parts.swift` | `DashModel` through `DashPage` and its `extension View` (everything before `struct Sidebar`) | AppKit, SwiftUI |
| `app/dashboard.swift` | `Sidebar` and `DashboardView` | AppKit, SwiftUI |
| `app/controller.swift` | `// MARK: - App` (`Act`, `Controller`) | AppKit, SwiftUI, UserNotifications, WidgetKit |
| `app/main.swift` | The `--test` / `--iconset` handling and the `NSApplication` start (lines 2340–2352) | AppKit |

- [ ] **Step 1: Record the baseline**

Run the self-check command with `main.swift snapshot.swift`. Expected: `ok`.

- [ ] **Step 2: Move the code**

`git mv main.swift app/main.swift`, then cut each section in the table above into its file, with that file's imports at the top. Leave `app/main.swift` with only the entry point. Don't add file header comments, or the Step 3 check will report them. Everything stays `internal` (the file has no `private` declarations today, so nothing loses access).

- [ ] **Step 3: Prove nothing but imports and blank lines changed**

Run:
```bash
diff <(git show HEAD:main.swift | grep -vE '^(import |$)' | sort) <(cat app/*.swift | grep -vE '^(import |$)' | sort)
```
Expected: no output.

- [ ] **Step 4: Point the build and README at `app/`**

In `build.sh:14`, replace `main.swift snapshot.swift` with `app/*.swift snapshot.swift`. In `README.md:198`, change the command to `swiftc -O app/*.swift snapshot.swift -o /tmp/Daymark`. In the Project Layout table, replace the `main.swift` row with one `app/` row that lists the files and what each holds, and change "the flat icon that `main.swift` draws" to "the flat icon that `app/look.swift` draws".

- [ ] **Step 5: Run the self-check and the full build**

Run the self-check command, then `sh build.sh`. Expected: `ok`, then `Built: …/Daymark.app`. Open the app and check that the menu and the dashboard (⌘D) look as they did before.

- [ ] **Step 6: Commit**

```bash
git add -A app build.sh README.md
git commit -m "refactor: split main.swift into files under app/"
```

---

### Task 2: Recognise errors by type, not by wording

**Files:**
- Modify: `app/issues.swift` (`fixFor`, remove `needsFullDiskAccess` and `exportFailed`)
- Modify: `app/pipeline.swift` (`readRows` throws `ReadFailure`; add `accessFailure`)
- Modify: `app/controller.swift` (`lastError: AppError?`, `refresh`, `issue`, `renderButton`, `exportCSV`)
- Test: `app/selftest.swift` (replace the check at the old `main.swift:466-467`)

**Interfaces:**
- Consumes: Task 1's file map.
- Produces:
  - `enum ReadFailure: Error, Equatable { case noAccess, sqlite(status: Int32, message: String), launch(String) }` in `app/pipeline.swift`
  - `func accessFailure(_ path: String) -> ReadFailure?` in `app/pipeline.swift`: returns `.noAccess` when `open(path, O_RDONLY)` fails with `EPERM` or `EACCES`, otherwise nil (closes the descriptor on success)
  - `enum AppError: Equatable { case history(String), read(ReadFailure), save(String), export(String) }` with `var message: String`, in `app/issues.swift`
  - `func fixFor(_ e: AppError) -> Fix` in `app/issues.swift`
  - `Controller.lastError: AppError?`

- [ ] **Step 1: Write the failing tests**

In `app/selftest.swift`, replace the `fixFor("Error: unable to open database file") …` check with:
```swift
check(fixFor(.read(.noAccess)) == .fullDiskAccess && fixFor(.history("x")) == .showHistory && fixFor(.export("Operation not permitted")) == .export
      && fixFor(.read(.sqlite(status: 1, message: "database is locked"))) == .retry
      && fixFor(.read(.sqlite(status: 1, message: "Error: unable to open database file"))) == .retry
      && fixFor(.read(.launch("x"))) == .retry && fixFor(.save("x")) == .retry, "each error kind picks its fix, whatever the message says")
let probe = NSTemporaryDirectory() + "daymark-probe-\(getpid())"
FileManager.default.createFile(atPath: probe, contents: Data("x".utf8))
check(accessFailure(probe) == nil, "a readable file is not an access failure")
chmod(probe, 0)
check(accessFailure(probe) == .noAccess, "an unreadable file is an access failure")
try? FileManager.default.removeItem(atPath: probe)
check(AppError.read(.sqlite(status: 1, message: "")).message == "sqlite3 exited with status 1", "an empty sqlite message still says something")
```

- [ ] **Step 2: Run the self-check to verify it fails**

Expected: a compile error naming `ReadFailure`, `AppError` or `accessFailure`.

- [ ] **Step 3: Add `ReadFailure` and `accessFailure`, and make `readRows` throw them**

`readRows` calls `accessFailure(db)` first and throws its result if non-nil. A `p.run()` failure becomes `.launch(error.localizedDescription)`. A non-zero exit becomes `.sqlite(status: p.terminationStatus, message: <trimmed stderr>)`.

- [ ] **Step 4: Add `AppError` and the new `fixFor`, and delete `needsFullDiskAccess` and `exportFailed`**

`fixFor`: `.history` → `.showHistory`, `.read(.noAccess)` → `.fullDiskAccess`, `.export` → `.export`, anything else → `.retry`. `message`:

| Case | `message` |
|---|---|
| `.history(m)`, `.save(m)` | `m` |
| `.read(.noAccess)` | `Full Disk Access is needed to read Screen Time` |
| `.read(.sqlite(s, m))` | `m`, or `sqlite3 exited with status <s>` when `m` is empty |
| `.read(.launch(m))` | `Couldn't start sqlite3: <m>` |
| `.export(m)` | `CSV export failed: <m>` |

- [ ] **Step 5: Switch the Controller to `AppError`**

- In `refresh`, a `loadError` sets `lastError = .history(e)`. A `ReadFailure` sets `.read(f)`, and any other thrown error (from `saveStore`) sets `.save(error.localizedDescription)`.
- `issue()` switches on `fixFor(e)` as before, using `e.message` wherever it used the string.
- `exportCSV` sets `.export(error.localizedDescription)`, and clears it with `if case .export = lastError`.
- The `renderButton` tooltip uses `lastError?.message`.

- [ ] **Step 6: Run the self-check to verify it passes**

Expected: `ok`.

- [ ] **Step 7: Check the real app without Full Disk Access**

`sh build.sh`, remove Daymark from System Settings → Privacy & Security → Full Disk Access, and open the app. Expected: ⚠ in the menu bar, and the menu shows `Daymark can't read Screen Time` with `Open Full Disk Access settings…`. Grant access again and wait a minute. Expected: the ring returns. If the menu shows `Try again` instead, then `open(2)` isn't seeing the macOS privacy denial. Stop and report it, and don't bring back the message-text matching.

- [ ] **Step 8: Commit**

```bash
git add app
git commit -m "fix: tell missing Full Disk Access from other errors by errno, not message text"
```

---

### Task 3: Follow the current timezone for days and hours

**Files:**
- Modify: `snapshot.swift:7-12` (replace `keyFmt` with `cal`, `dayKey` and `dayDate`) and its 3 call sites
- Modify: `app/model.swift` (delete `let cal`; it moves to `snapshot.swift`)
- Modify: every `keyFmt.string(from:)` / `keyFmt.date(from:)` call in `app/` (21 at 16c631f)
- Modify: `app/figures.swift` (`dashFmt` sets its time zone)
- Modify: `app/controller.swift` (observe timezone changes)
- Modify: `README.md` (Data & Storage table)
- Test: `app/selftest.swift`

**Interfaces:**
- Consumes: Task 1's file map.
- Produces, used by Task 4:
  - `var cal: Calendar` in `snapshot.swift`: `Calendar.current` with its `timeZone` set to `TimeZone.current`, built fresh on each access. The widget compiles `snapshot.swift` too, so it lives there, not in `app/`.
  - `func dayKey(_ d: Date) -> String` in `snapshot.swift`: `"yyyy-MM-dd"` from `cal.dateComponents([.year, .month, .day], from: d)`, zero-padded. Safe to call from any thread.
  - `func dayDate(_ k: String) -> Date?` in `snapshot.swift`: the start of that day in `cal`, or nil when `k` isn't `yyyy-MM-dd`. It returns nil unless `dayKey(result) == k`, because `Calendar.date(from:)` silently rolls month 13 over into the next year.

- [ ] **Step 1: Write the failing tests**

Add to `app/selftest.swift`, before `print("ok")`:
```swift
let savedZone = NSTimeZone.default
NSTimeZone.default = TimeZone(identifier: "UTC")!
let late = Date(timeIntervalSince1970: 1_790_897_400)  // 2026-10-01 23:30 UTC
check(dayKey(late) == "2026-10-01", "UTC day key")
NSTimeZone.default = TimeZone(identifier: "Asia/Karachi")!  // UTC+5
check(dayKey(late) == "2026-10-02" && cal.component(.hour, from: late) == 4, "day key and hour follow the zone in effect now")
let tz = aggregate([Seg(start: late, end: late.addingTimeInterval(3600), app: "A")])
check(tz.totals.keys.sorted() == ["2026-10-02"] && tz.detail["2026-10-02"]!.hours[4] == 1800 && tz.detail["2026-10-02"]!.hours[5] == 1800, "aggregate buckets in the current zone")
check(dayDate("2026-10-02").map(dayKey) == "2026-10-02" && dayDate("2026-13-40") == nil && dayDate("x") == nil, "dayDate round-trips and rejects bad keys")
NSTimeZone.default = savedZone
```
Check the epoch in the comment once with `date -u -r 1790897400`. Expected: `Thu Oct  1 23:30:00 UTC 2026`.

- [ ] **Step 2: Run the self-check to verify it fails**

Expected: a compile error for `dayKey` / `dayDate`.

- [ ] **Step 3: Add `dayKey` and `dayDate`, and replace `keyFmt`**

Replace the `keyFmt` declaration in `snapshot.swift` with `cal` and the two functions. Replace every `keyFmt.string(from: x)` with `dayKey(x)` and every `keyFmt.date(from: k)` with `dayDate(k)`, in both `snapshot.swift` and `app/`. `grep -rn keyFmt app snapshot.swift widget.swift` must come back empty.

- [ ] **Step 4: Move `cal` and give `dashFmt` the current zone**

Delete `let cal = Calendar.current` from `app/model.swift`. The computed `cal` from Step 3 in `snapshot.swift` replaces it. In `dashFmt`, set `d.timeZone = TimeZone.autoupdatingCurrent`.

- [ ] **Step 5: React to timezone changes in the running app**

In `Controller.init`, observe `NSNotification.Name.NSSystemTimeZoneDidChange` on `NotificationCenter.default`. The handler calls `NSTimeZone.resetSystemTimeZone()` and then `refresh()`.

- [ ] **Step 6: Document the re-bucketing limit**

Add a row to the README's Data & Storage table: **Time zones**, "Days and hours follow your Mac's current time zone. After a change, the last 7 days are counted again in the new zone, and because a stored day never shrinks, time near midnight can appear on both days."

- [ ] **Step 7: Run the self-check and the full build**

Expected: `ok`, then `Built: …`. Then, with the app running, change System Settings → General → Date & Time → Time Zone to a zone at least 3 hours away. Within a few seconds the menu's "Last 7 days" and the dashboard's Activity page should show the new zone's hours. Change it back afterwards.

- [ ] **Step 8: Commit**

```bash
git add app snapshot.swift README.md
git commit -m "fix: bucket days and hours in the current time zone"
```

---

### Task 4: Read Screen Time off the main thread

**Files:**
- Modify: `app/pipeline.swift` (add `ReadResult`, `summarize`)
- Modify: `app/controller.swift` (`refresh`, `setPaused`, `fix`, `init`)
- Test: `app/selftest.swift`

**Interfaces:**
- Consumes: `readRows(days:) throws -> [Seg]` throwing `ReadFailure` (Task 2), and `dayKey` (Task 3).
- Produces:
  - `struct ReadResult { var totals: [String: Double]; var detail: [String: Detail]; var todaySpan: (Date, Date)?; var todayPaused: TimeInterval }` in `app/pipeline.swift`
  - `func summarize(_ rows: [Seg], pauses: [(Date, Date)], now: Date) -> ReadResult`: `segments`, then `cut`, then `aggregate`. `todaySpan` is the first start to the last end of the cut segments whose `dayKey(start) == dayKey(now)`, and `todayPaused = pausedWithin(pauses, span)` (0 with no span), the same as today's `refresh`.
  - `Controller.refresh(then done: (() -> Void)? = nil)`

- [ ] **Step 1: Write the failing test**

Add to `app/selftest.swift`, using the existing `t(day, h, m)` and `row` helpers:
```swift
let rows = [row(t(1, 22), t(1, 23), "Y"), row(t(2, 9), t(2, 11), "A"), row(t(2, 13), t(2, 14), "B")]
let sum = summarize(rows, pauses: [(t(2, 10), t(2, 10, 30)), (t(2, 11, 30), t(2, 12))], now: t(2, 15))
check(sum.totals == aggregate(cut(segments(rows), [(t(2, 10), t(2, 10, 30)), (t(2, 11, 30), t(2, 12))])).totals, "summarize matches the pipeline")
check(sum.totals["2026-10-02"] == 2.5 * 3600, "the paused half hour is cut")
check(sum.todaySpan.map { $0.0 == t(2, 9) && $0.1 == t(2, 14) } == true, "today's span is first start to last end, yesterday left out")
check(sum.todayPaused == 3600, "both pauses inside today's span count")
check(summarize([], pauses: [], now: t(2, 15)).todaySpan == nil, "no rows, no span")
```

- [ ] **Step 2: Run the self-check to verify it fails**

Expected: a compile error for `summarize`.

- [ ] **Step 3: Implement `ReadResult` and `summarize`**

Port the body from the current `refresh` (the `cut(segments(…))`, `aggregate`, `todaySpan` and `todayPaused` lines). Then run the self-check. Expected: `ok`.

- [ ] **Step 4: Move the read to a serial queue**

New Controller state: `let readQueue = DispatchQueue(label: "com.goharattiq.screentimebar.read", qos: .utility)`, `var reading = false`, `var rereadQueued = false`, `var pauseGen = 0` and `var afterRead: [() -> Void] = []`.

`refresh(then:)`:
1. Append `done` to `afterRead`. If `loadError` is set, set `lastError` and call `render()`, run and clear `afterRead`, and return. Otherwise call `rollPause()`.
2. If `reading`, set `rereadQueued = true` and return.
3. Set `reading = true`. On the main thread, capture `days`, `pauseIntervals()`, `pauseGen` and `Date()`. On `readQueue`, run `Result { summarize(try readRows(days: d), pauses: p, now: n) }` and hop back with `DispatchQueue.main.async`.
4. On main: set `reading = false`. If `pauseGen` changed or `rereadQueued` is set, clear `rereadQueued`, call `refresh()` again, and return without applying.
5. Otherwise apply as today: `merge`, fill in `names`, set `todaySpan` / `todayPaused`, `days = daysBack`, `alerts()`, `saveStore`, `lastError = nil`, `lastRead = Date()`. On failure, set `lastError` as in Task 2.
6. Call `render()`, then run and clear `afterRead`.

`setPaused` increments `pauseGen` before `saveRender()`. `fix(.retry)` becomes `refresh { announce(self.issue().map { $0.title } ?? "Updated") }`. `Controller.init` calls `render()` once before the first `refresh()`, so the status item appears straight away during the long first backfill. Remove the `ponytail:` comment on `refresh`.

- [ ] **Step 5: Run the self-check and the full build**

Expected: `ok`, then `Built: …`.

- [ ] **Step 6: Check the in-flight cases by hand**

Quit Daymark. To make the first read slow, add `usleep(3_000_000)` at the top of `readRows`, then rebuild and open the app. While the menu bar still shows `0h 00m`, open the menu: it must open and respond right away. Click **Pause tracking for today** during those 3 seconds. Expected after the read: the header says `Paused since <now>`, and today's total is no larger than before the pause. Remove the `usleep`, rebuild, and confirm `git diff` doesn't contain it.

- [ ] **Step 7: Commit**

```bash
git add app
git commit -m "perf: read Screen Time on a background queue, apply results on the main thread"
```

---

## Order and independence

Task 1 comes first, because every later task edits its files. Tasks 2 and 3 are independent of each other. Task 4 depends on both: it uses `ReadFailure` from Task 2 and `dayKey` from Task 3, and `summarize` must be thread-safe, which Task 3 makes true by removing the shared `DateFormatter`.
