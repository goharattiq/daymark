<!-- ░▒▓█ DAYMARK — macOS Screen Time workday tracker █▓▒░ -->

<div align="center">

<img src="https://capsule-render.vercel.app/api?type=waving&color=0:4D9CF6,50:2A78D6,100:1D4FA8&height=220&section=header&text=Daymark&fontSize=60&fontColor=ffffff&fontAlignY=36&desc=Your%20workday%2C%20measured%20by%20macOS%20Screen%20Time&descAlignY=58&descSize=18&animation=fadeIn" width="100%" alt="Daymark" />

<img src="docs/icon.png" width="96" alt="Daymark app icon" />

<a href="https://git.io/typing-svg">
  <img src="https://readme-typing-svg.demolab.com?font=JetBrains+Mono&weight=600&size=20&duration=3000&pause=800&color=2A78D6&center=true&vCenter=true&width=720&lines=%E2%8F%B1%EF%B8%8F+A+goal+ring+that+fills+in+your+menu+bar;%F0%9F%AA%9F+A+Liquid+Glass+dashboard+with+a+sidebar;%F0%9F%A7%A9+Today%27s+hours+in+a+desktop+widget;%F0%9F%94%92+No+account%2C+no+network%3A+it+stays+on+your+Mac" alt="Typing tagline" />
</a>

<br/>

<!-- ── CORE STACK ─────────────────────────────────────────── -->
<p>
<img src="https://img.shields.io/badge/macOS-12%2B-000000?style=for-the-badge&logo=apple&logoColor=white" />
<img src="https://img.shields.io/badge/Swift-5.7%2B-F05138?style=for-the-badge&logo=swift&logoColor=white" />
<img src="https://img.shields.io/badge/SwiftUI-dashboard-0A84FF?style=for-the-badge&logo=swift&logoColor=white" />
<img src="https://img.shields.io/badge/AppKit-menu_bar-5E5CE6?style=for-the-badge&logo=apple&logoColor=white" />
</p>
<p>
<img src="https://img.shields.io/badge/Liquid_Glass-macOS_26%2B-5AC8FA?style=flat-square" />
<img src="https://img.shields.io/badge/WidgetKit-macOS_14%2B-FF9F0A?style=flat-square" />
<img src="https://img.shields.io/badge/dependencies-none-2EA44F?style=flat-square" />
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT license" /></a>
<img src="https://img.shields.io/badge/data-stays_on_your_Mac-555555?style=flat-square" />
<img src="https://img.shields.io/badge/self--check-built_in-0CA30C?style=flat-square" />
<img src="https://img.shields.io/badge/light_%26_dark-supported-1A1A19?style=flat-square" />
</p>

</div>

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/rainbow.png" width="100%" alt="divider" />

## 📡 Transmission

> **Daymark** reads the foreground app time that macOS already records for Screen Time and turns it into a
> **workday tracker**: today against your daily goal in the menu bar and on a desktop widget, and a glass dashboard
> with your daily and monthly history.

There's no account, no server and no network. Everything stays on your Mac.

<sub>Screenshots use made-up sample data.</sub>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/dashboard-dark.png">
  <img alt="The Daymark dashboard: a glass sidebar with pages and controls, today's progress ring, this week against the goal, metric tiles with change chips, and hours per day with a goal line" src="docs/dashboard-light.png">
</picture>

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## ✨ Highlights

| | |
|---|---|
| ⏱️ **Menu bar ring** | Fills toward your daily goal, next to today's time. Changes to a check mark when the goal is reached, and to a pause or leave symbol while tracking is off. |
| 📋 **Summary card** | The menu opens on today against the goal with a projected finish time, the last 7 days, your top apps and today's longest focus block. |
| 🪟 **Glass dashboard** | A native SwiftUI window with a floating sidebar and Liquid Glass cards on macOS 26 and later. It updates live with the menu and follows light and dark mode. |
| 🧩 **Desktop widget** | Today's hours, the goal ring and the finish estimate on your desktop or in Notification Center (macOS 14 and later). Click it to open the dashboard. |
| 📈 **Change chips** | Tiles carry a chip comparing the last 7, 14 or 30 full days with the days before them. A chip is green when the change helps and orange when it doesn't, so *more* app switches show orange. |
| 🎯 **Focus vs distraction** | Tag apps from the menu or the dashboard sidebar. The dashboard shows your focus share and colours the app breakdown by category. |
| ☕️ **Break reminders** | Based on real keyboard and mouse idle time. A gap of 5 minutes counts as a break. Each reminder and daily summary has a **Turn off** button on the notification itself. |
| 🏖️ **Pause & leave days** | Pause tracking for the rest of today, or mark leave days (from a week back to three weeks ahead). Leave days are left out of every figure. |
| 📤 **CSV export** | One click puts your full history on the Desktop. |
| 🩺 **Says what's wrong** | When Daymark can't read Screen Time, the menu and a banner on every dashboard page say why and offer the fix as a button. |
| ♿ **Keyboard & VoiceOver** | ⌘1 to ⌘4 switch pages, ⌘R refreshes and ⌃⌘S hides the sidebar. VoiceOver reads chart columns, app rows and category pickers, and animations follow Reduce Motion. |

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 🛰️ System Architecture

```mermaid
flowchart LR
    KDB[("🗄️ knowledgeC.db<br/>/app/usage")] -->|sqlite3 · read-only| PIPE

    subgraph APP["⏱️ Daymark — one Swift binary"]
        PIPE["🧮 Pipeline<br/>clip overlaps · cut pauses<br/>split by hour"]
        STORE[("💾 history.js<br/>daily totals + detail")]
        CTRL["🎛️ Controller<br/>refresh every 60 s"]
        IDLE["⌨️ Idle timer<br/>every 30 s"]
    end

    PIPE -->|merge · totals only grow| STORE
    STORE --> CTRL
    CTRL --> BAR["🔵 Menu bar ring"]
    CTRL --> MENU["📋 Menu + summary card"]
    CTRL -->|live| DASH["🪟 Dashboard window<br/>sidebar · pages · controls"]
    DASH -.->|same actions as the menu| CTRL
    IDLE --> NOTE["🔔 Break · goal · summary<br/>notifications"]
    CTRL --> NOTE
    CTRL --> CSV["📤 CSV on the Desktop"]
    CTRL -->|on change| SNAP[("🧾 widget.json<br/>today's snapshot")]
    SNAP -->|read-only, sandboxed| WIDGET["🧩 Desktop widget<br/>WidgetKit extension"]
    WIDGET -.->|"daymark://dashboard"| DASH
```

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 🚀 Ignition Sequence

**Download** → get `Daymark-x.y.zip` from the [latest release](https://github.com/goharattiq/daymark/releases/latest), unzip it and move Daymark.app to Applications. The build isn't notarized, so the first time macOS blocks it: open it once, then click **Open Anyway** in System Settings → Privacy & Security. Then grant access as below.

**Or build it yourself.** Prerequisites → macOS 12+ · Xcode Command Line Tools (`xcode-select --install`) · optional: Xcode 26+ for the glass app icon · optional: a toolchain with the macOS 14 SDK (Xcode or Command Line Tools 15+) for the desktop widget; without it the app still builds, just without the widget

```bash
# 1 ── Build: runs the self-check, bundles ~/Applications/Daymark.app, quits any running copy
sh build.sh

# 2 ── Launch
open ~/Applications/Daymark.app
```

Then grant access and, optionally, open it at login:

1. 🔐 **Full Disk Access.** Go to System Settings → Privacy & Security → Full Disk Access and add Daymark. macOS keeps Screen Time data in `knowledgeC.db`, which apps can only read with this permission. Until you grant it, the menu bar shows ⚠.
2. 🔁 **Open at login.** Go to System Settings → General → Login Items and add Daymark.

<div align="center">

**⏱️ Ring in the menu bar → click it for the summary · ⌘D for the dashboard**

</div>

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 📋 The Menu

<table>
<tr><td width="380" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/menu-dark.png">
  <img width="360" alt="The Daymark menu: today's 5h 08m of an 8h goal with a progress bar and the line On pace to reach 8h around 7:20 PM, a 7-day bar chart with a leave day, the top four apps coloured by focus, distraction or neutral, longest block, app switches and this week, then the menu items" src="docs/menu-light.png">
</picture>

</td><td valign="top">

Click the ring in the menu bar. The menu opens on a summary card:

- **Today** against the goal, with a progress bar and when you're on pace to reach it
- **Last 7 days** as bars against the goal line, with leave days marked
- **Top apps today**, each coloured by its focus, distraction or neutral tag
- **Longest block**, **app switches** and **this week** so far

Below the card are the same controls as the dashboard sidebar: pause for today, leave days, focus and distraction tags, the daily goal, break reminders, the daily summary, CSV export and **Open Dashboard** (⌘D).

If something is wrong, such as missing Full Disk Access, the menu says so at the top with a button for the fix.

</td></tr>
</table>

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 🪟 The Dashboard

Open it from the menu with **Open Dashboard** (⌘D), or launch Daymark again from Spotlight or Finder. A floating glass sidebar holds the pages and the same controls as the menu bar menu, so you can work from either.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/dashboard-apps-dark.png">
  <img alt="The Apps page for the last 30 days: the focus balance bar split into focus, distraction and neutral time, and ten apps with their icons, category, share and hours" src="docs/dashboard-apps-light.png">
</picture>

<table>
<tr><td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/dashboard-activity-dark.png">
  <img alt="The Activity page: average minutes per hour of the day as a column chart peaking late morning, with the busiest hour named underneath and a sortable table by hour" src="docs/dashboard-activity-light.png">
</picture>

<p align="center"><b>Activity</b> · when in the day you work</p>

</td><td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/dashboard-history-dark.png">
  <img alt="The History page: a sortable table of the last 30 days with hours and h:mm for each day, and leave days marked" src="docs/dashboard-history-light.png">
</picture>

<p align="center"><b>History</b> · every day or month in a table</p>

</td></tr>
</table>

<table>
<tr><td valign="top">

**🧭 Pages**

| Page | Shows |
|---|---|
| **Overview** | Today's ring, this week, the metric tiles and hours per day or month |
| **Apps** | Focus balance and your top 10 apps |
| **Activity** | Average minutes per hour of day, as a chart and a table |
| **History** | Every day or month in a sortable native table |

</td><td valign="top">

**🎛️ Controls**

| Control | Does |
|---|---|
| **Pause tracking** | Stops counting until you resume or until midnight |
| **Leave days** | Switches for a week back to three weeks ahead |
| **Focus & distraction** | A Focus / Neutral / Distraction picker per app |
| **Goal · Breaks · Summary** | Pop-up menus for the goal hours, break interval and summary time, with when each alert fires written underneath |
| **Export CSV** | Your full history, saved to the Desktop |
| **Refresh** (⌘R) | Reads Screen Time again now, beside the "Updated" time |

</td></tr>
</table>

**Keyboard:** ⌘1 to ⌘4 switch between Overview, Apps, Activity and History. ⌘R refreshes. ⌃⌘S, or the sidebar button beside the window controls, hides the sidebar and shows it again; the dashboard remembers which. All of them are also in the View menu. VoiceOver reads each chart column, each app with its category, and announces refreshes, pauses and exports.

**When something is wrong**, a banner at the top of every page says what happened and gives the fix as a button, such as **Open Full Disk Access settings**. The sidebar's "Updated" time turns into a "Not updated since" warning while Daymark can't read Screen Time, and a **Notifications are off** row appears under the alert controls when macOS blocks notifications.

The range picker at the top of each page covers 7, 14 or 30 days, all days, or totals by month. Hover a column for details, or use **Show as table** under the chart. Each tile opens the page behind its number. Change chips appear on the 7, 14 and 30 day ranges once there's enough history to compare, and say "better" or "worse" as well as using colour. Today is left out of the comparison until it ends, so a morning doesn't count as a drop.

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 🧩 Desktop widget

A small widget puts today on your desktop or in Notification Center.

<p align="center">
  <img width="230" alt="The Daymark widget in light mode: Today, 5h 08m of 8h, a ring at 64%, Goal around 7:20 PM, as of 3:42 PM" src="docs/widget-light.png">
  &nbsp;
  <img width="230" alt="The same widget in dark mode" src="docs/widget-dark.png">
</p>

| It shows | Detail |
|---|---|
| **Today's hours** | Against your goal, with a ring and its percentage. The ring turns green, with a check mark in the text, once the goal is reached. |
| **Status line** | The same estimate the menu shows, such as "Goal around 5:40 PM", or why Daymark can't update. |
| **As of time** | When Daymark last read Screen Time. The widget shows the last known hours and never counts forward on its own. |

**Add it:** right-click the desktop, choose **Edit Widgets…**, search for **Daymark** and add the small widget. Click it to open the dashboard.

It needs macOS 14 or later. The widget updates about every 15 minutes, and sooner when the goal is reached, tracking is paused or the day changes, so read the "as of" time for how fresh it is. The menu bar stays live.

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 🛠️ Command Deck

<table>
<tr><td>

**⚙️ Build & Run**
```bash
sh build.sh
open ~/Applications/Daymark.app
```

</td><td>

**🔏 Stable signing**
```bash
# keeps Full Disk Access across rebuilds
SIGN_ID="Apple Development: …" sh build.sh
```

</td><td>

**🧪 Self-check only**
```bash
swiftc -O app/*.swift snapshot.swift -o /tmp/Daymark
/tmp/Daymark --test   # prints "ok"
```

</td></tr>
</table>

> `build.sh` always runs `--test` first and stops if any check fails.

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 🧬 Tech Constellation

<div align="center">

| Layer | Technology |
|-------|-----------|
| **Menu bar** | AppKit · `NSStatusItem` · `NSMenu` with a SwiftUI summary card |
| **Dashboard** | SwiftUI in an `NSHostingView` · native `Table` · custom column charts |
| **Glass** | `glassEffect` (Liquid Glass) on macOS 26+ · materials and `NSVisualEffectView` before |
| **Data** | the system `sqlite3`, read-only, on `knowledgeC.db` · JSON in `history.js` |
| **Breaks** | `CGEventSource` input idle time, checked every 30 s |
| **Widget** | WidgetKit small widget in an app extension, reading a JSON snapshot the app writes to Application Support |
| **Alerts** | `UserNotifications`: break, goal reached, daily summary |
| **Build** | `swiftc` · `actool` for the layered icon (`iconutil` without Xcode) · `codesign` (ad-hoc, or `SIGN_ID`) |
| **Quality** | a built-in `--test` self-check that runs before every build |

</div>

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 🔧 Data & Storage

<details>
<summary><b>▶ Where the numbers come from, and where they're kept</b></summary>

| Topic | Detail |
|-------|--------|
| **Source** | `/app/usage` in `~/Library/Application Support/Knowledge/knowledgeC.db`. Overlapping records are clipped, so the per-app, per-hour and daily figures all add up to the same total. |
| **History** | macOS only keeps about 4 weeks of Screen Time data, so Daymark saves daily totals and per-app detail to `~/Library/Application Support/Daymark/history.js`. Months of history build up while it runs. |
| **Widget** | The app writes today's figures to `widget.json` in the same folder when they change. The widget is sandboxed, may only read that folder, and never counts forward on its own. |
| **Lag** | macOS writes usage a few minutes late, so totals can trail real time slightly. Break reminders use live input idle time instead, so they aren't affected. |
| **Pause** | Pausing removes the paused time from today's totals from that moment on. The pause ends by itself at midnight, and it can't remove time that has already been counted. |
| **Leave days** | Left out of the dashboard figures, streak, weekly target, notifications and CSV. The usage is still recorded, so un-marking a day brings it back. |
| **Time zones** | Days and hours follow your Mac's current time zone. After a change, the last 7 days are counted again in the new zone, and because a stored day never shrinks, time near midnight can appear on both days. |

</details>

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## ⚠️ Non-Negotiable Protocols

> Load-bearing invariants. Break them and the history quietly goes wrong.

- 📈 **Totals only grow.** macOS purges old rows, so a smaller re-read must never overwrite a stored day.
- 🧩 **A partial day never clobbers detail.** The oldest day in the 7-day read window is incomplete, so its per-app detail only replaces stored detail when it's at least as complete.
- ✂️ **Pauses are cut before aggregating.** The merge keeps the larger total, so paused time has to be removed first.
- 📦 **Never write inside the signed `.app`.** All data lives in Application Support.
- 🗂️ **Keep the `window.HISTORY = ` prefix and the move from `Screen Time Bar` to `Daymark`,** so existing history still loads. If the move fails, the app keeps using the old folder rather than starting empty.
- 🧱 **macOS 12 is the floor.** Put any newer API behind `#available` with a fallback, and compile with `-target …-macos12.0`.

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 🩺 Troubleshooting

| Symptom | Fix |
|---|---|
| ⚠ in the menu bar | Full Disk Access is missing or was reset. Use **Open Full Disk Access settings** in the menu or the dashboard banner, remove Daymark from the list and add it again. |
| Access resets after every rebuild | The build is ad-hoc signed, and a new signature can drop the grant. Build with `SIGN_ID` set to a stable codesigning identity. |
| No break reminders or summary | Allow notifications in System Settings → Notifications → Daymark. Use **Send test notification** in the menu's Break reminder submenu to check. |
| Today looks a few minutes behind | That's normal. macOS writes Screen Time data with a short delay. |
| Widget isn't in the gallery | Open Daymark once, wait a few seconds, then search again. If it disappears after a rebuild, do the same. The widget needs macOS 14 or later. |

<details>
<summary><b>▶ Upgrading from Clocked or Screen Time Bar</b></summary>

The app is now called Daymark. It was Screen Time Bar first, then Clocked.

- `build.sh` removes the old `Clocked.app` and `Screen Time Bar.app`.
- Your history carries over. On first launch Daymark moves `~/Library/Application Support/Screen Time Bar` to `~/Library/Application Support/Daymark`.
- The app is at a new path, so grant Full Disk Access again and remove the old entry from the list.
- If the old app opened at login, add Daymark to Login Items.
- The bundle ID changed from `com.goharattiq.screentimebar` to `com.goharattiq.daymark`. `build.sh` copies the old settings over once. macOS sees a new app, so grant Full Disk Access and notifications again, and re-add the widget if it shows a blank tile.

</details>

<img src="https://raw.githubusercontent.com/andreasbm/readme/master/assets/lines/aqua.png" width="100%" alt="divider" />

## 🧭 Project Layout

| File | Role |
|---|---|
| `app/` | The app, one file per concern: `main.swift` (entry point and the `--test` and `--iconset` switches), `model.swift` (the history store and its Codable types), `pipeline.swift` (the Screen Time reader and the aggregation, plus the break reminder tick), `figures.swift` (the dashboard's figures, pure), `selftest.swift` (the `--test` self-check), `look.swift` (palette, symbols and the icon), `menu-header.swift` (the SwiftUI header of the menu), `issues.swift` (what is wrong and how to fix it), `dashboard-parts.swift` and `dashboard.swift` (the SwiftUI dashboard), and `controller.swift` (the menu bar item, the menu, refresh and notifications). |
| `snapshot.swift` | The widget snapshot format and what the widget shows, compiled into the app and the widget. |
| `widget.swift` | The WidgetKit extension: reads `widget.json` and draws the small widget. |
| `build.sh` | Compiles, runs the self-check, compiles the icon and the widget, and bundles, signs and registers `Daymark.app`. |
| `AppIcon.icon` | The app icon as a layered Icon Composer document: the day's ring with an orange marker at its head. With Xcode 26 or later, `build.sh` compiles it, and macOS 26 and later render it as glass with dark, tinted and clear variants. Without Xcode the build uses the flat icon that `app/look.swift` draws, so keep the two in step. |
| `docs/` | README images (captured from the app with made-up sample data), plus the design and plan for each feature. |

<img src="https://capsule-render.vercel.app/api?type=waving&color=0:1D4FA8,50:2A78D6,100:4D9CF6&height=140&section=footer&text=Clock%20out%20on%20time%20%E2%8F%B1%EF%B8%8F&fontSize=26&fontColor=ffffff&fontAlignY=70" width="100%" alt="footer" />

<div align="center">

_Built with SwiftUI & AppKit · no servers, no accounts, just your Mac_

Released under the [MIT License](LICENSE).

</div>
