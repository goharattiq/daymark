# Daymark

macOS menu bar app that turns macOS Screen Time into a workday tracker: today's foreground app time against your daily goal, and a dashboard with daily and monthly history.

**Menu bar:** a ring that fills toward your daily goal, plus today's time. The menu opens on a summary card: today vs the goal with a projected finish time, the last 7 days, your top apps and today's longest focus block. Below the card are the controls: Pause/Resume for today, Leave days, marking apps as Focus or Distraction, the daily goal, break reminders, a daily summary notification, CSV export and the dashboard.

**Dashboard:** today and this week against your goal, hours per day or month with a goal line, streak and average tiles, where the time went by app, average activity by hour of day, longest focus block and app switches per hour. It follows the system light or dark appearance.

Break reminders use real keyboard and mouse idle time, because macOS writes app usage to `knowledgeC.db` a few minutes late. A gap of 5 minutes counts as a break.

Pause tracking (menu) removes the paused time from today's totals from that moment on, and it ends by itself at midnight. It can't be applied to time that has already been counted.

Leave days (menu, a week back to three weeks ahead) are left out of the dashboard figures, streak, weekly target, notifications and CSV. The usage is still recorded, so un-marking a day brings it back.

```sh
sh build.sh   # builds ~/Applications/Daymark.app, runs the self-check first, quits any running copy
open ~/Applications/Daymark.app
```

1. Grant the app **Full Disk Access** (System Settings → Privacy & Security), because macOS keeps the data in `knowledgeC.db`. Until then the menu bar shows a ⚠ symbol.
2. macOS only keeps about 4 weeks of data, so the app saves daily totals to `~/Library/Application Support/Screen Time Bar/history.js`. Monthly history builds up while it runs.

**App icon:** `AppIcon.icon` is a layered Icon Composer document: the day's ring with an orange marker at its head. With Xcode 26 or later installed, `build.sh` compiles it, and macOS 26 and later render it as glass with dark, tinted and clear variants. With only the Command Line Tools the build falls back to a flat icon that `main.swift` draws itself. To change the icon, open `AppIcon.icon` in Icon Composer (Xcode → Open Developer Tool) and keep `appIcon` in `main.swift` and the logo in `dashboard.html` in step.

**Upgrading from Clocked or Screen Time Bar:** the app is now called Daymark. `build.sh` removes the old `Clocked.app` and `Screen Time Bar.app`, and your history carries over, because the data folder keeps its first name. The new app is at a new path, so grant Full Disk Access once more (remove the old entry from the list). If the old app opened at login, add Daymark in System Settings → General → Login Items.

The build is ad-hoc signed, so a rebuild can reset the Full Disk Access grant (remove and re-add the app if the menu bar shows ⚠). Set `SIGN_ID` to a stable codesigning identity to avoid that.
