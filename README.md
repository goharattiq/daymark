# Screen Time Bar

macOS menu bar app that shows today's foreground app time (from macOS Screen Time) and opens a dashboard with daily and monthly history.

**Menu bar:** today vs your daily goal with a projected finish time, top apps (mark each as Focus, Distraction or Neutral), break reminders, a daily summary notification, CSV export, Pause/Resume for today, Leave days, and the dashboard.

**Dashboard:** hours per day or month with a goal line, week and streak tiles, where the time went by app, average activity by hour of day, longest focus block and app switches per hour.

Break reminders use real keyboard and mouse idle time, because macOS writes app usage to `knowledgeC.db` a few minutes late. A gap of 5 minutes counts as a break.

Pause tracking (menu) removes the paused time from today's totals from that moment on, and it ends by itself at midnight. It can't be applied to time that has already been counted.

Leave days (menu, a week back to three weeks ahead) are left out of the dashboard figures, streak, weekly target, notifications and CSV. The usage is still recorded, so un-marking a day brings it back.

```sh
sh build.sh   # builds ~/Applications/Screen Time Bar.app, runs the self-check first
open ~/Applications/Screen\ Time\ Bar.app
```

1. Grant the app **Full Disk Access** (System Settings → Privacy & Security), because macOS keeps the data in `knowledgeC.db`. Until then the menu bar shows 🖥 ⚠️.
2. macOS only keeps about 4 weeks of data, so the app saves daily totals to `~/Library/Application Support/Screen Time Bar/history.js`. Monthly history builds up while it runs.

The build is ad-hoc signed, so a rebuild can reset the Full Disk Access grant (remove and re-add the app if the menu shows ⚠️). Set `SIGN_ID` to a stable codesigning identity to avoid that.
