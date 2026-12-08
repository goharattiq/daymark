import AppKit
import SwiftUI
import UserNotifications
import WidgetKit

// MARK: - App

final class Act { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f } }

/// The app's view of the user's notification setting: nil while undecided, so the first alert still asks.
/// Provisional (quiet) and ephemeral delivery count as allowed.
func notificationsAllowed(_ s: UNAuthorizationStatus) -> Bool? {
    switch s {
    case .notDetermined: return nil
    case .denied: return false
    default: return true
    }
}

final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)  // strong ref, or it vanishes
    var store = Store()
    var loadError: String?
    var lastError: AppError?
    var lastRead: Date?  // last refresh that read Screen Time without an error
    var days = 3650  // first refresh backfills everything macOS still has; later ones only need the recent week
    var todaySpan: (Date, Date)?
    var todayPaused: TimeInterval = 0  // paused time between today's first and last activity
    var lastSnapshot: Snapshot?  // what widget.json last held
    var lastWriteError: String?  // the widget.json write failure already logged, so a persistent one isn't logged every refresh
    var block = Block()
    var notifOK: Bool?  // nil until the permission prompt is answered
    var window: NSWindow?
    let dash = DashModel()
    lazy var viewMenu = ViewMenu(dash)
    var icons: [String: NSImage] = [:]  // bundle id -> 16pt app icon
    let readQueue = DispatchQueue(label: "com.goharattiq.screentimebar.read", qos: .utility)  // sqlite3 and the pipeline; results are applied on main
    var reading = false  // a read is in flight on readQueue
    var rereadQueued = false  // a refresh came in during that read: its result is dropped and the read runs again
    var pauseGen = 0  // bumped by setPaused: a read that cut with an older pause list must never be applied
    var afterRead: [() -> Void] = []  // run after the next render that follows a read

    override init() {
        super.init()
        dash.icon = { [weak self] in self?.icon($0) }
        dash.refresh = { [weak self] in self?.fix(.retry) }
        dash.fix = { [weak self] in self?.fix($0) }
        dash.setPaused = { [weak self] on in
            self?.setPaused(on)
            announce(on ? "Tracking paused" : "Tracking resumed")
        }
        dash.toggleLeave = { [weak self] in self?.toggleLeave($0) }
        dash.setCategory = { [weak self] in self?.setCategory($0, $1) }
        dash.setConfig = { [weak self] change in
            guard let self else { return }
            change(&self.store.config)
            self.saveRender()
        }
        dash.exportCSV = { [weak self] in self?.exportCSV() }
        try? FileManager.default.removeItem(atPath: dataDir + "/dashboard.html")  // left by versions that showed an HTML dashboard
        do { store = try loadStore() } catch { loadError = error.localizedDescription }
        let sub = NSMenu(), main = NSMenu(), top = NSMenuItem()  // minimal main menu so ⌘W / ⌘Q work while the window is up
        sub.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        sub.addItem(withTitle: "Quit \(brandName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        top.submenu = sub
        main.addItem(top)
        main.addItem(viewMenu.item())
        NSApp.mainMenu = main
        let nc = UNUserNotificationCenter.current()
        nc.delegate = self
        // every repeating alert carries a one-click way to stop it
        nc.setNotificationCategories(Set([("break", "Turn off break reminders"), ("summary", "Turn off daily summary")].map {
            UNNotificationCategory(identifier: $0.0, actions: [UNNotificationAction(identifier: "off", title: $0.1, options: [])], intentIdentifiers: [])
        }))
        nc.requestAuthorization(options: [.alert, .sound]) { ok, _ in DispatchQueue.main.async { self.notifOK = ok; self.render() } }
        // the system zone is cached per process: drop it, then count the last days again in the new zone
        NotificationCenter.default.addObserver(forName: NSNotification.Name.NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            NSTimeZone.resetSystemTimeZone()
            self?.refresh()
        }
        render()  // the status item shows at once, before the first (long, backfilling) read lands; publishSnapshot waits for that read
        refresh()
        Timer.scheduledTimer(withTimeInterval: refreshSecs, repeats: true) { [weak self] _ in self?.refresh() }
        Timer.scheduledTimer(withTimeInterval: tickSecs, repeats: true) { [weak self] _ in self?.tick() }
    }

    // MARK: notifications

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])  // otherwise banners are suppressed while our own window is frontmost
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let off = r.actionIdentifier == "off", cat = r.notification.request.content.categoryIdentifier
        DispatchQueue.main.async {
            if off && cat == "break" { self.store.config.breakMins = 0; self.saveRender() }
            if off && cat == "summary" { self.store.config.summaryHour = 0; self.saveRender() }
            done()
        }
    }

    /// requestAuthorization answers once, at launch: re-read the real setting so switching notifications on (or off) in
    /// System Settings reaches the menu, the dashboard banner and the reminders without a restart. Reading never prompts.
    func recheckNotifications() {
        UNUserNotificationCenter.current().getNotificationSettings { st in
            guard let ok = notificationsAllowed(st.authorizationStatus) else { return }  // undecided: the launch request is still out
            DispatchQueue.main.async {
                guard ok != self.notifOK else { return }
                self.notifOK = ok
                self.render()
            }
        }
    }

    func applicationDidBecomeActive(_ n: Notification) { recheckNotifications() }  // e.g. opening the dashboard after System Settings

    func notify(_ title: String, _ body: String, category: String = "") {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.categoryIdentifier = category
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func tick() {
        if store.pausedAt != nil || store.leave.contains(dayKey(Date())) { block = Block(); return }  // paused or on leave: not working, so no break reminders and a fresh block on resume
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if breakTick(&block, idle: idle, now: Date(), mins: store.config.breakMins), notifOK == true, let st = block.start {
            notify("Time for a break", "You've been going for \(Int(Date().timeIntervalSince(st) / 60)) minutes. Stand up, stretch, look away for 5.", category: "break")
        }
    }

    func alerts() {
        guard notifOK == true else { return }  // not marking as sent while undecided, so the next refresh retries
        let now = Date(), tk = dayKey(now), secs = Double(store.days[tk] ?? 0), cfg = store.config
        guard !store.leave.contains(tk) else { return }
        if secs >= Double(cfg.goalHours * 3600), store.state["goalDay"] != tk {
            store.state["goalDay"] = tk
            notify("Goal reached 🎉", "\(hm(secs)) of screen time today, \(cfg.goalHours)h goal done.")
        }
        if cfg.summaryHour > 0, cal.component(.hour, from: now) >= cfg.summaryHour, secs > 0, store.state["summaryDay"] != tk {
            store.state["summaryDay"] = tk
            let d = store.detail[tk]
            let top = (d?.apps.sorted { $0.value > $1.value }.prefix(3).map { "\(name($0.key)) \(hm(Double($0.value)))" } ?? []).joined(separator: ", ")
            notify("Today: \(hm(secs)) of \(cfg.goalHours)h", [top.isEmpty ? nil : "Top: " + top, d.map { "Longest block \(hm(Double($0.longest)))" }].compactMap { $0 }.joined(separator: " · "),
                   category: "summary")
        }
    }

    // MARK: data

    func name(_ id: String) -> String { store.names[id] ?? id.split(separator: ".").last.map(String.init) ?? id }

    func icon(_ id: String) -> NSImage? {
        if let i = icons[id] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        i.size = NSSize(width: 16, height: 16)
        icons[id] = i
        return i
    }

    /// Reads Screen Time on readQueue and applies the result on main. `done` runs after the render that shows the result.
    func refresh(then done: (() -> Void)? = nil) {
        if let done { afterRead.append(done) }
        recheckNotifications()
        if let e = loadError {
            lastError = .history(e)
            render()
            return runAfterRead()
        }
        rollPause()
        if reading { rereadQueued = true; return }
        reading = true
        let d = days, p = pauseIntervals(), g = pauseGen, n = Date()
        readQueue.async { [weak self] in  // captured values only: no store, no saving, off the main thread
            let r = Result { summarize(try readRows(days: d), pauses: p, now: n) }
            DispatchQueue.main.async { self?.applyRead(r, gen: g) }
        }
    }

    func applyRead(_ r: Result<ReadResult, Error>, gen: Int) {
        reading = false
        if gen != pauseGen || rereadQueued {  // cut with an out-of-date pause list (merge would keep the paused time for good), or asked for again
            rereadQueued = false
            return refresh()
        }
        do {
            let s = try r.get()
            merge(&store, totals: s.totals, detail: s.detail)
            for id in Set(s.detail.values.flatMap { $0.apps.keys }) where store.names[id] == nil {
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                store.names[id] = url?.deletingPathExtension().lastPathComponent ?? id.split(separator: ".").last.map(String.init) ?? id
            }
            todaySpan = s.todaySpan
            todayPaused = s.todayPaused
            days = daysBack
            alerts()
            try saveStore(store)
            lastError = nil
            lastRead = Date()
        } catch let f as ReadFailure {
            lastError = .read(f)
        } catch {
            lastError = .save(error.localizedDescription)
        }
        render()
        runAfterRead()
    }

    func runAfterRead() {
        let cbs = afterRead
        afterRead = []
        cbs.forEach { $0() }
    }

    /// Closed pauses plus the open one. Open = until forever (only data that exists gets trimmed).
    func pauseIntervals() -> [(Date, Date)] {
        store.pauses.map { (Date(timeIntervalSince1970: $0.from), Date(timeIntervalSince1970: $0.to)) }
            + (store.pausedAt.map { [(Date(timeIntervalSince1970: $0), Date.distantFuture)] } ?? [])
    }

    /// A pause only lasts for the day it was started: ends at that day's midnight.
    func rollPause() {
        guard let a = store.pausedAt else { return }
        let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date(timeIntervalSince1970: a)))!
        if Date() >= end {
            store.pauses.append(Pause(from: a, to: end.timeIntervalSince1970))
            store.pausedAt = nil
        }
    }

    func setPaused(_ on: Bool) {
        let now = Date().timeIntervalSince1970
        if on, store.pausedAt == nil {
            store.pausedAt = now
        } else if !on, let a = store.pausedAt {
            store.pauses.append(Pause(from: a, to: now))
            store.pausedAt = nil
            block = Block()
        }
        pauseGen += 1  // a read already in flight cut with the old pause list
        saveRender()  // persist even if the database read below fails
        refresh()
    }

    func toggleLeave(_ k: String) {
        if let i = store.leave.firstIndex(of: k) { store.leave.remove(at: i) } else { store.leave.append(k) }
        store.leave.sort()
        saveRender()
    }

    func saveRender() {
        if loadError == nil { try? saveStore(store) }
        render()
    }

    /// What is wrong right now, in words, with its fix. nil when everything works.
    func issue() -> Issue? {
        if loadError != nil {
            return Issue(title: "\(brandName) can't open its history",
                         detail: "\((histPath as NSString).abbreviatingWithTildeInPath) can't be read, so \(brandName) won't save over it and lose your days. Move the file somewhere else and reopen \(brandName) to start a new history.",
                         fix: .showHistory)
        }
        guard let err = lastError else { return nil }
        let e = err.message
        switch fixFor(err) {
        case .fullDiskAccess:
            return Issue(title: "\(brandName) can't read Screen Time",
                         detail: "macOS only shares Screen Time with apps that have Full Disk Access. Add \(brandName) under Privacy & Security → Full Disk Access. Until then the figures here stay as they were.",
                         fix: .fullDiskAccess)
        case .export: return Issue(title: "The CSV wasn't saved", detail: sentence(e), fix: .export)
        default: return Issue(title: "\(brandName) couldn't update", detail: sentence(e) + " It tries again every minute.", fix: .retry)
        }
    }

    func fix(_ f: Fix) {
        switch f {
        case .fullDiskAccess: NSWorkspace.shared.open(fdaURL)
        case .notifications: NSWorkspace.shared.open(notificationsURL)
        case .export: exportCSV()
        case .showHistory: NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: histPath)])
        case .retry:
            refresh { announce(self.issue().map { $0.title } ?? "Updated") }
        }
    }

    // MARK: menu

    @objc func run(_ s: NSMenuItem) { (s.representedObject as? Act)?.f() }

    func mi(_ title: String, checked: Bool = false, image: NSImage? = nil, _ f: (() -> Void)? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: f == nil ? nil : #selector(run(_:)), keyEquivalent: "")
        i.target = self
        i.state = checked ? .on : .off
        i.image = image
        if let f { i.representedObject = Act(f) }
        return i
    }

    func parent(_ title: String, image: NSImage?, _ items: [NSMenuItem]) -> NSMenuItem {
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        top.image = image
        let sub = NSMenu()
        for i in items { sub.addItem(i) }
        top.submenu = sub
        return top
    }

    func choice(_ title: String, image: NSImage?, _ cur: Int, _ opts: [(String, Int)], _ set: @escaping (Int) -> Void) -> NSMenuItem {
        parent("\(title): \(opts.first { $0.1 == cur }?.0 ?? "\(cur)")", image: image, opts.map { label, v in mi(label, checked: v == cur) { set(v); self.saveRender() } })
    }

    func setCategory(_ id: String, _ cat: String) {
        store.config.focus.removeAll { $0 == id }
        store.config.distraction.removeAll { $0 == id }
        if cat == "focus" { store.config.focus.append(id) }
        if cat == "distraction" { store.config.distraction.append(id) }
        saveRender()
    }

    func category(_ id: String) -> String { store.config.focus.contains(id) ? "focus" : store.config.distraction.contains(id) ? "distraction" : "neutral" }

    func appItem(_ id: String, _ secs: Int) -> NSMenuItem {
        let top = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let t = NSMutableAttributedString(string: name(id) + "   ")
        t.append(NSAttributedString(string: hm(Double(secs)), attributes: [.foregroundColor: NSColor.secondaryLabelColor,
                                                                          .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)]))
        top.attributedTitle = t
        top.image = icon(id) ?? sym("app.dashed")
        if let c = ["focus": blue, "distraction": orange][category(id)] {  // a coloured dot in the check column; the submenu names the category
            top.state = .on
            top.onStateImage = dot(c)
        }
        let sub = NSMenu()
        for (label, cat) in [("Focus", "focus"), ("Distraction", "distraction"), ("Neutral", "neutral")] {
            sub.addItem(mi(label, checked: category(id) == cat) { self.setCategory(id, cat) })
        }
        top.submenu = sub
        return top
    }

    /// Status item: a goal ring (or a state symbol) and the time, in monospaced digits so the item doesn't shift every minute.
    func renderButton(secs: Double, goal: Double, paused: Bool, onLeave: Bool) {
        guard let b = item.button else { return }
        var img: NSImage?, text = " " + hm(secs)
        if lastError != nil {
            img = sym("exclamationmark.triangle.fill")
            text = ""
        } else if onLeave {
            img = sym("beach.umbrella", "sun.max")
            text = " Leave"
        } else if paused {
            img = sym("pause.circle")
        } else if secs >= goal {
            img = sym("checkmark.circle.fill")
        } else {
            img = ringGlyph(secs / goal)
        }
        img = img?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) ?? img
        img?.isTemplate = true
        b.image = img
        b.imagePosition = .imageLeading
        b.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        b.title = text
        b.toolTip = lastError.map { "\(brandName): \($0.message)" } ?? "\(brandName): \(hm(secs)) of \(Int(goal / 3600))h today"
    }

    func header(now: Date, secs: Double, onLeave: Bool, paused: Date?, d: Detail?) -> Header {
        let cfg = store.config, goal = Double(cfg.goalHours * 3600), sod = cal.startOfDay(for: now)
        let fmt = DateFormatter(), df = DateFormatter(), wf = DateFormatter()
        fmt.dateFormat = "h:mm a"
        df.dateFormat = "EEEE, d MMM"
        wf.dateFormat = "EEEEE"
        var h = Header(date: df.string(from: now), secs: secs, goalHours: cfg.goalHours, leave: onLeave)
        let pausedToday = pausedWithin(pauseIntervals(), sod, now)
        if onLeave {
            h.lines.append((symName("beach.umbrella", "sun.max"), "Today is leave, not counted anywhere"))
        } else if let p = paused {
            h.lines.append(("pause.circle", "Paused since \(fmt.string(from: p)), time is not counted"))
        } else if secs >= goal {
            h.lines.append(("checkmark.seal", "Goal reached for today"))
        } else if let f = projectedFinish(secs: secs, goal: goal, span: todaySpan, paused: todayPaused) {
            h.lines.append(("clock", cal.isDateInToday(f) ? "On pace to reach \(cfg.goalHours)h around \(fmt.string(from: f))" : "Not on pace to reach \(cfg.goalHours)h today"))
        }
        if paused == nil, pausedToday >= 60 { h.lines.append(("pause.circle", "Paused today: \(hm(pausedToday)), not counted")) }
        h.week = (0..<7).reversed().map { i in
            let day = cal.date(byAdding: .day, value: -i, to: now)!, k = dayKey(day)
            return DayBar(id: k, letter: wf.string(from: day), secs: Double(min(store.days[k] ?? 0, 86400)), today: i == 0, leave: store.leave.contains(k))
        }
        if !onLeave {
            h.apps = (d?.apps ?? [:]).sorted { $0.value > $1.value }.prefix(4).map { AppRow(id: $0.key, name: name($0.key), icon: icon($0.key), secs: Double($0.value), cat: category($0.key)) }
        }
        let monday = cal.date(byAdding: .day, value: -((cal.component(.weekday, from: now) + 5) % 7), to: sod)!
        let week = (0..<7).map { cal.date(byAdding: .day, value: $0, to: monday)! }.filter { $0 <= now }.map { dayKey($0) }
            .filter { !store.leave.contains($0) }.reduce(0.0) { $0 + Double(store.days[$1] ?? 0) }
        let block = onLeave ? nil : d.flatMap { $0.longest > 0 ? $0 : nil }
        h.stats = [("Longest block", block.map { hm(Double($0.longest)) } ?? "–"), ("App switches", block.map { "\($0.switches)" } ?? "–"), ("This week", hm(week))]
        return h
    }

    func render() {
        let now = Date(), tk = dayKey(now), cfg = store.config
        let secs = Double(store.days[tk] ?? 0), goal = Double(cfg.goalHours * 3600), d = store.detail[tk]
        let paused = store.pausedAt.map { Date(timeIntervalSince1970: $0) }, onLeave = store.leave.contains(tk)
        renderButton(secs: secs, goal: goal, paused: paused != nil, onLeave: onLeave)
        let iss = issue()
        if let i = iss, i != dash.issue, window?.isVisible == true { announce(i.title) }  // a new problem while the dashboard is up
        dash.store = store  // the dashboard window, if open, follows along
        dash.now = now
        dash.lastRead = lastRead
        dash.issue = iss
        dash.notificationsOff = notifOK == false

        var lines: [NSMenuItem] = []  // warnings first: a fresh install opens in the Full Disk Access state, and the fix must not sit below the card
        if let i = iss {  // the same words and fix as the dashboard banner
            let head = mi(i.title, image: sym("exclamationmark.triangle"))
            head.toolTip = i.detail
            lines.append(head)
            lines.append(mi(i.fix.label + "…", image: sym(i.fix.symbol)) { self.fix(i.fix) })
        }
        if notifOK == false {
            lines.append(mi("Notifications are off", image: sym("bell.slash")))
            lines.append(mi(Fix.notifications.label + "…", image: sym(Fix.notifications.symbol)) { self.fix(.notifications) })
        }
        if !lines.isEmpty { lines.append(.separator()) }
        let head = NSMenuItem(), hv = NSHostingView(rootView: HeaderView(h: header(now: now, secs: secs, onLeave: onLeave, paused: paused, d: d)))
        hv.frame = NSRect(origin: .zero, size: hv.fittingSize)
        head.view = hv
        lines.append(head)
        lines.append(.separator())

        lines.append(mi(paused != nil ? "Resume tracking" : "Pause tracking for today", image: sym(paused != nil ? "play.circle" : "pause.circle")) { self.setPaused(paused == nil) })
        let lf = DateFormatter()
        lf.dateFormat = "EEE, d MMM"
        lines.append(parent("Leave days", image: sym("calendar.badge.minus", "calendar"), (-7...21).map { i in  // a week back for forgotten ones, three weeks ahead for planned leave
            let day = cal.date(byAdding: .day, value: i, to: now)!, k = dayKey(day)
            return mi(lf.string(from: day) + (i == 0 ? "  (today)" : ""), checked: store.leave.contains(k)) { self.toggleLeave(k) }
        }))
        lines.append(.separator())

        let apps = (d?.apps ?? [:]).sorted(by: { $0.value > $1.value }).prefix(8).map { appItem($0.key, $0.value) }
        lines.append(parent("Focus & distraction apps", image: sym("tag"), apps.isEmpty ? [mi("No app data yet")] : apps))
        lines.append(parent("Last 7 days", image: sym("chart.bar"), (0..<daysBack).map { i in
            let day = cal.date(byAdding: .day, value: -i, to: now)!, dk = dayKey(day)
            let t = NSMutableAttributedString(string: lf.string(from: day) + "   ")
            t.append(NSAttributedString(string: store.leave.contains(dk) ? "Leave" : hm(Double(min(store.days[dk] ?? 0, 86400))),
                                        attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)]))
            let m = mi("")
            m.attributedTitle = t
            return m
        }))
        lines.append(.separator())

        lines.append(choice("Daily goal", image: sym("target"), cfg.goalHours, [6, 7, 8, 9, 10].map { ("\($0)h", $0) }) { self.store.config.goalHours = $0 })
        let brk = choice("Break reminder", image: sym("cup.and.saucer", "figure.walk"), cfg.breakMins, [("Off", 0), ("Every 30 min", 30), ("Every 50 min", 50), ("Every 90 min", 90)]) { self.store.config.breakMins = $0 }
        brk.submenu?.addItem(.separator())
        brk.submenu?.addItem(mi("Send test notification", image: sym("bell.badge", "bell")) { self.notify(brandName, "Notifications are working.") })
        lines.append(brk)
        lines.append(choice("Daily summary", image: sym("bell"), cfg.summaryHour, [("Off", 0), ("5 PM", 17), ("6 PM", 18), ("7 PM", 19)]) { self.store.config.summaryHour = $0 })
        lines.append(.separator())
        lines.append(mi("Export CSV to Desktop", image: sym("square.and.arrow.down")) { self.exportCSV() })
        let dash = mi("Open Dashboard", image: sym("chart.bar.xaxis", "chart.bar")) { self.openDashboard() }
        dash.keyEquivalent = "d"
        lines.append(dash)
        let quit = NSMenuItem(title: "Quit \(brandName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = sym("power")
        lines.append(quit)

        let menu = NSMenu()
        for l in lines { menu.addItem(l) }
        item.menu = menu
        publishSnapshot(now: now)
    }

    // MARK: widget

    func snapshot(now: Date) -> Snapshot {
        let day = dayKey(now), secs = Double(store.days[day] ?? 0), goal = Double(store.config.goalHours * 3600)
        return Snapshot(day: day, secs: secs, goalHours: store.config.goalHours,
                        finish: projectedFinish(secs: secs, goal: goal, span: todaySpan, paused: todayPaused)?.timeIntervalSince1970,
                        pausedAt: store.pausedAt, leave: store.leave.contains(day), problem: widgetProblem(issue()),
                        asOf: lastRead?.timeIntervalSince1970)
    }

    /// Writes widget.json when it changed (even while history.js can't be read: the widget then says so) and reloads the widget when needsReload says to.
    func publishSnapshot(now: Date) {
        // nothing until the first read has finished or failed: a snapshot from before it carries old figures with no as-of time,
        // and once written, figure-only changes don't reload the widget, so it would sit there for up to 15 minutes
        guard lastRead != nil || lastError != nil else { return }
        let new = snapshot(now: now)
        guard new != lastSnapshot else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        do {
            // a fresh install fails its first read before saveStore ever creates the folder, and that is when the widget most needs its problem line
            try FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
            try enc.encode(new).write(to: URL(fileURLWithPath: dataDir + "/" + snapshotFile), options: .atomic)
            lastWriteError = nil
        } catch {
            // Deliberately not an Issue: a widget file isn't worth a banner. Logged (once per distinct message, not every refresh) so a widget that never updates can be diagnosed.
            let msg = error.localizedDescription
            if msg != lastWriteError { NSLog("\(brandName): couldn't write \(snapshotFile): \(msg)") }
            lastWriteError = msg
            return
        }
        if needsReload(lastSnapshot, new) {
            WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        }
        lastSnapshot = new
    }

    // MARK: actions

    func exportCSV() {
        func q(_ s: String) -> String { s.contains(where: { ",\"\n".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        var rows = ["date,hours,hh_mm_ss,top_app,longest_block_min,app_switches"]
        for k in store.days.keys.sorted() where !store.leave.contains(k) {
            let s = store.days[k]!, d = store.detail[k]
            let top = d?.apps.max { $0.value < $1.value }.map { name($0.key) } ?? ""
            rows.append([k, String(format: "%.2f", Double(s) / 3600), hms(s), q(top), d.map { String($0.longest / 60) } ?? "", d.map { String($0.switches) } ?? ""].joined(separator: ","))
        }
        let url = URL(fileURLWithPath: NSHomeDirectory() + "/Desktop/screen_time_history.csv")
        do {
            try (rows.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            if case .export = lastError { lastError = nil; render() }
            NSWorkspace.shared.activateFileViewerSelecting([url])
            announce("Saved \(url.lastPathComponent) to the Desktop")
        } catch {
            lastError = .export(error.localizedDescription)
            render()
        }
    }

    func openDashboard() {
        refresh()
        if window == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 820),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            let hv = NSHostingView(rootView: DashboardView(model: dash))
            if #available(macOS 13.0, *) { hv.sizingOptions = [.minSize] }  // the window sets the size, not the scroll view's ideal one
            win.title = brandName
            win.titleVisibility = .hidden  // the floating toolbar carries the name
            win.titlebarAppearsTransparent = true
            // An empty unified toolbar makes the title bar taller and moves the window controls in from the corner, so they sit inside
            // the floating sidebar's rounded corner instead of across its edge. It holds no items: the page header is the toolbar.
            let bar = NSToolbar(identifier: "Dashboard")
            bar.allowsUserCustomization = false
            win.toolbar = bar
            win.toolbarStyle = .unified
            win.titlebarSeparatorStyle = .none
            win.isOpaque = false  // clear, so the page's vibrancy shows the desktop through the glass
            win.backgroundColor = .clear
            win.minSize = NSSize(width: 780, height: 560)
            win.contentView = hv
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.center()
            win.setFrameAutosaveName("Dashboard")
            window = win
        }
        NSApp.setActivationPolicy(.regular)  // a Dock icon only while the window is open
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if let win = window { measureControls(win) }
    }

    /// Tells the dashboard where AppKit put the close, minimise and zoom buttons, so the sidebar toggle and the header line up with them on any macOS.
    func measureControls(_ win: NSWindow) {
        win.layoutIfNeeded()
        guard let close = win.standardWindowButton(.closeButton), let zoom = win.standardWindowButton(.zoomButton), !close.isHidden else { return }
        let r = close.convert(close.bounds, to: nil).union(zoom.convert(zoom.bounds, to: nil)), h = win.frame.height
        let c = CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
        if c != dash.windowControls { dash.windowControls = c }
    }

    func windowWillClose(_ n: Notification) { NSApp.setActivationPolicy(.accessory) }

    // daymark://dashboard (the widget's tap target) opens the dashboard, also when it launches the app
    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { $0.scheme == "daymark" }) { openDashboard() }
    }

    // launching the app again (Spotlight/Finder) opens the dashboard instead of doing nothing
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDashboard()
        return false
    }
}
