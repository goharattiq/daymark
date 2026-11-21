# Daymark desktop widget — design

Date: 2026-11-21 · Size: small change (short design)

## Why

A glance at the desktop should say how many hours you've worked today and when you'll reach your goal, without opening the menu bar.

## What it shows

One **small** widget, no other sizes:

```
┌───────────────────┐
│ Today       ◔ 64% │   ring + percent of the goal (green once reached)
│ 5h 07m            │   today's hours, last known value
│ of 8h             │
│                   │
│ Goal around 5:40PM│   the status line (below)
│ as of 2:31 PM     │   when Daymark last read Screen Time
└───────────────────┘
```

The status line uses the menu's wording and the same estimate (`projectedFinish`: remaining time at today's pace):

| State | Status line |
|---|---|
| On pace | "Goal around 5:40 PM" |
| Under 30 min worked today (no estimate yet) | "Estimate after 30 min" |
| Estimate falls after midnight | "Not on pace for 8h today" |
| Goal reached | "Goal reached ✓" with a green ring |
| Paused | "Paused since 1:10 PM" |
| Leave day | "Leave day, not counted" (no ring) |
| Daymark can't read Screen Time | "Daymark can't read Screen Time" |
| Snapshot is from an earlier day | 0h, "Daymark hasn't updated today". It never shows yesterday's hours as today's. |

Status is never shown by colour alone. The widget has a VoiceOver label like "5 hours 7 minutes of 8, goal around 5:40 PM, as of 2:31 PM". Clicking it opens the dashboard.

## Freshness (decided)

macOS redraws widgets about every 15 minutes, not every minute. Between updates the widget shows the **last known hours with an "as of" time**. It doesn't count forward: a guessed number would overshoot whenever you step away. The menu bar stays the live view.

## Approaches

1. **Snapshot file + read-only folder access (chosen).** On every refresh the app writes a small `widget.json` (today's key, seconds, goal, finish time, pause/leave/error state, last-read time) next to `history.js`. The sandboxed widget can read that folder through a read-only temporary-exception entitlement. A throwaway test on this Mac (macOS 27.2, ad-hoc signed) showed the widget loading and reading the folder from its sandbox.
2. **Widget reads `history.js` and works it out itself.** Rejected. The finish estimate needs today's first and last activity, which only the app gets from Screen Time, and it would duplicate the model in a second binary.
3. **Shared App Group container.** Rejected. It needs an Apple Developer team, and Daymark is ad-hoc signed.

## How it's built

- **Files:** a new `widget.swift` (the widget) and a new shared `snapshot.swift`. The shared file holds the snapshot format and the status-line logic, and is compiled into both binaries so they can't drift. `main.swift` keeps its top-level code; the widget build uses `-parse-as-library`.
- **App side:** after each `refresh()` and on pause, leave or goal changes, write `widget.json` (atomically, in Application Support, never inside the `.app`). Ask WidgetKit to reload at once when the state changes (pause, leave, goal reached, a new day, an error). Figure-only changes are picked up by the widget's own 15-minute refresh, which keeps within WidgetKit's daily reload budget. The app keeps its macOS 12 floor: `WidgetCenter` exists from macOS 11.
- **Widget side:** a `StaticConfiguration` with `.systemSmall` only and a `containerBackground`. The timeline has one entry for now plus one at the next midnight, so a stale day flips to "hasn't updated today", with a `.after(15 min)` refresh policy. It finds the real home with `getpwuid`, because `NSHomeDirectory()` is the sandbox container. Minimum macOS 14, when desktop widgets arrived.
- **Click:** `widgetURL(daymark://dashboard)`. The app registers the `daymark` URL scheme and opens the dashboard, so the click works whether or not Daymark is already running.
- **`build.sh`:**
  - Compile the widget with `-application-extension -Xlinker -e -Xlinker _NSExtensionMain`. Without the entry point the extension crashes on launch; the test hit this.
  - Bundle it as `Contents/PlugIns/DaymarkWidget.appex` with an `NSExtensionPointIdentifier` of `com.apple.widgetkit-extension` and `CFBundlePackageType` `XPC!`.
  - Sign the appex with entitlements (`app-sandbox`, plus `temporary-exception.files.home-relative-path.read-only` for `/Library/Application Support/Screen Time Bar/`), then sign the app, without `--deep`.
  - Re-register with `lsregister -f` and `pluginkit -a`, since the build deletes and recreates the app.
- **Self-check (`--test`):** snapshot round-trip, the stale-day rule, and the status line for each state in the table.
- **README:** a Widget section (add it via Edit Widgets, needs macOS 14+) and a troubleshooting row for "not in the gallery".

## Goals, non-goals, anti-goals

- **Goal:** today's hours and the finish estimate, readable at a glance on the desktop.
- **Non-goals:** other sizes, top apps, the week, buttons in the widget (pause etc.), counting forward between updates.
- **Anti-goals:**
  - showing yesterday's hours as today's
  - presenting a guess as a measured number
  - raising the app's macOS 12 floor
  - writing inside the signed `.app`
  - slowing the 60-second refresh

## Left to the builder

- Exact snapshot field names.
- The reload throttle interval.
- How the widget shares Daymark's colours (copy the two hex pairs into `snapshot.swift` or the widget).
- Whether `build.sh` bumps `CFBundleVersion` each build so macOS notices the new widget sooner.
