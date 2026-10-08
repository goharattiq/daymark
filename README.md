# Screen Time Bar

macOS menu bar app that shows today's foreground app time (from macOS Screen Time) and opens a dashboard with daily and monthly history.

```sh
sh build.sh   # builds ~/Applications/Screen Time Bar.app, runs the self-check first
open ~/Applications/Screen\ Time\ Bar.app
```

1. Grant the app **Full Disk Access** (System Settings → Privacy & Security), because macOS keeps the data in `knowledgeC.db`. Until then the menu bar shows 🖥 ⚠️.
2. macOS only keeps about 4 weeks of data, so the app saves daily totals to `~/Library/Application Support/Screen Time Bar/history.js`. Monthly history builds up while it runs.

The build is ad-hoc signed, so each rebuild resets the Full Disk Access grant. Set `SIGN_ID` to a stable codesigning identity to avoid that.
