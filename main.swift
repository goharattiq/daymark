import AppKit
import WebKit
import UserNotifications

let daysBack = 7
let refreshSecs: TimeInterval = 60
let tickSecs: TimeInterval = 30
let idleGap: TimeInterval = 300  // 5 min without input or app usage = a break, ends a focus block
let db = NSHomeDirectory() + "/Library/Application Support/Knowledge/knowledgeC.db"
let dataDir = NSHomeDirectory() + "/Library/Application Support/Screen Time Bar"  // never write inside the signed .app
let histPath = dataDir + "/history.js"  // dashboard.html loads this; also our only store
let prefix = "window.HISTORY = "
let cal = Calendar.current

struct Failure: LocalizedError { let errorDescription: String? }

// MARK: - Model (persisted as JSON inside history.js; missing keys fall back to defaults)

struct Detail: Codable, Equatable {
    var apps: [String: Int] = [:]  // bundle id -> seconds
    var hours = [Int](repeating: 0, count: 24)
    var longest = 0  // longest focus block, seconds
    var switches = 0  // app changes inside focus blocks
}

struct Config: Codable {
    var goalHours = 8, breakMins = 50, summaryHour = 18  // 0 = off
    var focus: [String] = [], distraction: [String] = []  // bundle ids
    init() {}
    enum CodingKeys: String, CodingKey { case goalHours, breakMins, summaryHour, focus, distraction }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        goalHours = try c.decodeIfPresent(Int.self, forKey: .goalHours) ?? 8
        breakMins = try c.decodeIfPresent(Int.self, forKey: .breakMins) ?? 50
        summaryHour = try c.decodeIfPresent(Int.self, forKey: .summaryHour) ?? 18
        focus = try c.decodeIfPresent([String].self, forKey: .focus) ?? []
        distraction = try c.decodeIfPresent([String].self, forKey: .distraction) ?? []
    }
}

struct Pause: Codable, Equatable { var from: Double, to: Double }  // epoch seconds

struct Store: Codable {
    var updated = ""
    var days: [String: Int] = [:]  // "yyyy-MM-dd" -> seconds. Plain numbers so history from before `detail` existed still works
    var detail: [String: Detail] = [:]
    var names: [String: String] = [:]  // bundle id -> display name
    var config = Config()
    var state: [String: String] = [:]  // "summaryDay"/"goalDay": notified already today
    var pauses: [Pause] = []  // closed pauses, kept for good: the launch backfill re-reads every day and must trim them again
    var pausedAt: Double?  // epoch seconds; set while tracking is paused
    var leave: [String] = []  // "yyyy-MM-dd" days left out of every figure (still recorded, so un-marking restores them)
    init() {}
    enum CodingKeys: String, CodingKey { case updated, days, detail, names, config, state, pauses, pausedAt, leave }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        updated = try c.decodeIfPresent(String.self, forKey: .updated) ?? ""
        days = try c.decodeIfPresent([String: Int].self, forKey: .days) ?? [:]
        detail = try c.decodeIfPresent([String: Detail].self, forKey: .detail) ?? [:]
        names = try c.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
        config = try c.decodeIfPresent(Config.self, forKey: .config) ?? Config()
        state = try c.decodeIfPresent([String: String].self, forKey: .state) ?? [:]
        pauses = try c.decodeIfPresent([Pause].self, forKey: .pauses) ?? []
        pausedAt = try c.decodeIfPresent(Double.self, forKey: .pausedAt)
        leave = try c.decodeIfPresent([String].self, forKey: .leave) ?? []
    }
}

func loadStore() throws -> Store {
    guard let s = try? String(contentsOfFile: histPath, encoding: .utf8) else { return Store() }
    guard s.hasPrefix(prefix), let st = try? JSONDecoder().decode(Store.self, from: Data(s.dropFirst(prefix.count).utf8)) else {
        throw Failure(errorDescription: "history.js is unreadable; not overwriting")  // overwriting would erase the history
    }
    return st
}

func saveStore(_ s: Store) throws {
    var s = s
    s.updated = ISO8601DateFormatter().string(from: Date())
    let enc = JSONEncoder()
    enc.outputFormatting = .sortedKeys
    try FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
    try (prefix + String(decoding: try enc.encode(s), as: UTF8.self)).write(toFile: histPath, atomically: true, encoding: .utf8)
}

// MARK: - Data pipeline

struct Seg { var start: Date, end: Date, app: String }

let keyFmt: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

func readRows(days: Int) throws -> [Seg] {
    // Date's reference date is the Mac 2001 epoch, same as ZSTARTDATE
    let cutoff = Int(Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSinceReferenceDate)
    let q = "SELECT ZSTARTDATE, ZENDDATE, ZVALUESTRING FROM ZOBJECT WHERE ZSTREAMNAME = '/app/usage' AND ZSTARTDATE >= \(cutoff) ORDER BY ZSTARTDATE;"
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")  // absolute: Finder-launched apps get a bare PATH
    p.arguments = ["-readonly", db, q]
    p.standardOutput = out
    p.standardError = err
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    guard p.terminationStatus == 0 else {
        let msg = errText.trimmingCharacters(in: .whitespacesAndNewlines)
        throw Failure(errorDescription: msg.isEmpty ? "sqlite3 failed (grant Full Disk Access?)" : msg)
    }
    return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
        let f = line.split(separator: "|", omittingEmptySubsequences: false)
        guard f.count >= 2, let s = Double(f[0]), let e = Double(f[1]) else { return nil }
        return Seg(start: Date(timeIntervalSinceReferenceDate: s), end: Date(timeIntervalSinceReferenceDate: e), app: f.count > 2 && !f[2].isEmpty ? String(f[2]) : "unknown")
    }
}

/// Non-overlapping segments: each row's start is clipped to the previous end, so every figure below sums to the same total.
func segments(_ rows: [Seg]) -> [Seg] {
    var out: [Seg] = [], cursor = Date.distantPast
    for r in rows.sorted(by: { $0.start < $1.start }) {
        let s = max(r.start, cursor)
        guard r.end > s else { continue }
        out.append(Seg(start: s, end: r.end, app: r.app))
        cursor = r.end
    }
    return out
}

/// Remove paused time from the segments (one segment can split in two). Must run before aggregate/merge: merge only keeps the larger total.
func cut(_ segs: [Seg], _ pauses: [(Date, Date)]) -> [Seg] {
    var out = segs
    for (a, b) in pauses {
        out = out.flatMap { s -> [Seg] in
            guard s.start < b, s.end > a else { return [s] }
            return [s.start < a ? Seg(start: s.start, end: a, app: s.app) : nil, s.end > b ? Seg(start: b, end: s.end, app: s.app) : nil].compactMap { $0 }
        }
    }
    return out
}

func pausedWithin(_ ps: [(Date, Date)], _ a: Date, _ b: Date) -> TimeInterval {
    ps.reduce(0) { $0 + max(0, min($1.1, b).timeIntervalSince(max($1.0, a))) }
}

/// Split at hour boundaries (which includes midnight) -> totals, per-app and per-hour seconds, focus blocks, app switches.
func aggregate(_ segs: [Seg]) -> (totals: [String: Double], detail: [String: Detail]) {
    var totals: [String: Double] = [:], apps: [String: [String: Double]] = [:], hours: [String: [Double]] = [:]
    for s in segs {
        var cur = s.start
        while cur < s.end {
            let next = min(s.end, cal.dateInterval(of: .hour, for: cur)!.end)
            let d = keyFmt.string(from: cur), secs = next.timeIntervalSince(cur)
            totals[d, default: 0] += secs
            apps[d, default: [:]][s.app, default: 0] += secs
            hours[d, default: [Double](repeating: 0, count: 24)][cal.component(.hour, from: cur)] += secs
            cur = next
        }
    }
    var longest: [String: Int] = [:], switches: [String: Int] = [:]
    var blockStart: Date?, lastEnd: Date?, lastApp = ""
    func close() {
        if let bs = blockStart, let le = lastEnd {
            let d = keyFmt.string(from: bs)  // a block that crosses midnight counts for the day it started
            longest[d] = max(longest[d] ?? 0, Int(le.timeIntervalSince(bs)))
        }
    }
    for s in segs {
        if let le = lastEnd, s.start.timeIntervalSince(le) < idleGap {
            if s.app != lastApp { switches[keyFmt.string(from: blockStart!), default: 0] += 1 }
        } else {
            close()
            blockStart = s.start
        }
        lastEnd = s.end
        lastApp = s.app
    }
    close()
    var detail: [String: Detail] = [:]
    for d in totals.keys {
        detail[d] = Detail(apps: (apps[d] ?? [:]).mapValues { Int($0.rounded()) }, hours: (hours[d] ?? []).map { Int($0.rounded()) },
                           longest: longest[d] ?? 0, switches: switches[d] ?? 0)
    }
    return (totals, detail)
}

/// Totals only grow (macOS purges old rows). Detail is replaced only by a day at least as complete as the stored one:
/// the oldest day in a 7-day read window is partial and must not clobber good detail.
func merge(_ s: inout Store, totals: [String: Double], detail: [String: Detail]) {
    for (k, v) in totals {
        let t = Int(v.rounded()), old = s.days[k] ?? 0
        if t + 60 >= old, let d = detail[k] { s.detail[k] = d }
        s.days[k] = max(old, t)
    }
}

func hm(_ secs: Double) -> String {
    let m = Int(secs) / 60
    return "\(m / 60)h" + String(format: "%02dm", m % 60)
}

func hms(_ secs: Int) -> String { String(format: "%d:%02d:%02d", secs / 3600, secs / 60 % 60, secs % 60) }

/// Pace-based finish time: remaining work at today's active rate (first to last activity). nil until ~30 min of data.
func projectedFinish(secs: Double, goal: Double, span: (Date, Date)?, paused: TimeInterval = 0) -> Date? {
    guard let (a, b) = span, secs >= 1800, secs < goal else { return nil }
    let rate = min(1, secs / max(1, b.timeIntervalSince(a) - paused))  // paused time is not slow work
    return b.addingTimeInterval((goal - secs) / rate)
}

// MARK: - Break reminders (real-time input idle; knowledgeC lags by minutes)

struct Block { var start: Date?, last: Date?, notified = 0 }

/// One tick of the work-block tracker. Returns true when a break reminder is due.
func breakTick(_ b: inout Block, idle: TimeInterval, now: Date, mins: Int) -> Bool {
    let slept = b.last.map { now.timeIntervalSince($0) > idleGap } ?? false  // the key press that wakes a Mac resets idle, so check tick gaps too
    if idle >= idleGap {
        b = Block(last: now)
        return false
    }
    if slept || b.start == nil { b = Block(start: now.addingTimeInterval(-idle), last: now) }
    b.last = now
    guard mins > 0, let st = b.start else { return false }
    let k = Int(now.timeIntervalSince(st) / Double(mins * 60))
    if k > b.notified {
        b.notified = k
        return true
    }
    return false
}

// MARK: - Self-check (run by build.sh; must not touch UserNotifications, the bare binary has no bundle)

func selfTest() {
    func check(_ ok: Bool, _ msg: String) { if !ok { fatalError("FAIL: " + msg) } }
    func t(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 10, day: day, hour: h, minute: m))! }
    func row(_ a: Date, _ b: Date, _ app: String) -> Seg { Seg(start: a, end: b, app: app) }

    let segs = segments([row(t(1, 9), t(1, 10), "A"), row(t(1, 9, 30), t(1, 11), "B"),  // overlap: B clipped to 10-11
                         row(t(1, 23), t(2, 1), "C")])                                    // crosses midnight
    let (totals, detail) = aggregate(segs)
    check(totals["2026-10-01"] == 3 * 3600 && totals["2026-10-02"] == 3600, "totals \(totals)")
    let d1 = detail["2026-10-01"]!
    check(d1.apps == ["A": 3600, "B": 3600, "C": 3600], "apps \(d1.apps)")
    check(d1.apps.values.reduce(0, +) == 3 * 3600 && d1.hours.reduce(0, +) == 3 * 3600, "per-app and per-hour sums equal the total")
    check(d1.hours[9] == 3600 && d1.hours[10] == 3600 && d1.hours[23] == 3600, "hours \(d1.hours)")
    check(detail["2026-10-02"]!.hours[0] == 3600, "hour 0 on day 2")
    check(d1.longest == 2 * 3600 && d1.switches == 1, "block \(d1.longest) switches \(d1.switches)")  // A->B joined; C is a separate block
    check(hm(3 * 3600 + 5 * 60) == "3h05m" && hms(3725) == "1:02:05", "formatting")

    var s = Store()
    s.days["d"] = 20000
    s.detail["d"] = Detail(longest: 111)
    merge(&s, totals: ["d": 5000], detail: ["d": Detail(longest: 5)])  // partial window-edge day: keep the fuller one
    check(s.days["d"] == 20000 && s.detail["d"]?.longest == 111, "partial day must not clobber")
    merge(&s, totals: ["d": 20010], detail: ["d": Detail(longest: 7)])  // at least as complete: replace
    check(s.days["d"] == 20010 && s.detail["d"]?.longest == 7, "fuller day replaces")
    let legacy = try? JSONDecoder().decode(Store.self, from: Data(#"{"updated":"x","days":{"2026-09-16":25165}}"#.utf8))
    check(legacy?.days["2026-09-16"] == 25165 && legacy?.config.goalHours == 8, "old history.js still loads")

    var ps = Store()
    ps.pauses = [Pause(from: 100, to: 200)]
    ps.pausedAt = 300
    let rt = try? JSONDecoder().decode(Store.self, from: JSONEncoder().encode(ps))
    check(rt?.pauses == ps.pauses && rt?.pausedAt == 300, "pauses survive save/load")
    check((try? JSONDecoder().decode(Store.self, from: Data(#"{"days":{}}"#.utf8)))?.pausedAt == nil, "files without pauses still load")
    ps.leave = ["2026-10-21"]
    check((try? JSONDecoder().decode(Store.self, from: JSONEncoder().encode(ps)))?.leave == ["2026-10-21"] && Store().leave.isEmpty, "leave days survive save/load")

    let a = t(1, 9, 0)
    check(projectedFinish(secs: 1000, goal: 28800, span: (a, a.addingTimeInterval(2000))) == nil, "too little data")
    let f = projectedFinish(secs: 3600, goal: 8 * 3600, span: (a, a.addingTimeInterval(7200)))!  // active half the time
    check(f == a.addingTimeInterval(7200 + 14 * 3600), "projection")

    let p = [(t(1, 9, 30), t(1, 10))]  // pause 9:30-10:00 trims A to 9:00-9:30
    let (ct, cd) = aggregate(cut(segs, p))
    let c1 = cd["2026-10-01"]!
    check(ct["2026-10-01"] == 9000, "cut total \(ct)")
    check(c1.apps == ["A": 1800, "B": 3600, "C": 3600] && c1.hours[9] == 1800 && c1.hours[10] == 3600, "cut per-app/hour \(c1)")
    check(cut(segs, [(t(1, 8), t(1, 12))]).allSatisfy { $0.start >= t(1, 23) }, "pause swallows whole segments")
    check(cut(segs, [(t(1, 9, 45), Date.distantFuture)]).isEmpty == false && cut(segs, [(t(1, 9, 45), Date.distantFuture)]).last!.end == t(1, 9, 45), "open pause trims everything after it")
    check(cut(segs, []).count == segs.count && pausedWithin(p, t(1, 9), t(1, 9, 45)) == 900, "no pause = no change, overlap maths")
    let fp = projectedFinish(secs: 3600, goal: 8 * 3600, span: (a, a.addingTimeInterval(9000)), paused: 1800)!  // same pace as the 2h/1h case
    check(fp == a.addingTimeInterval(9000 + 14 * 3600), "pause time excluded from pace")

    var b = Block(), fired: [Int] = []
    for i in 0...220 where breakTick(&b, idle: 1, now: a.addingTimeInterval(Double(i) * 30), mins: 50) { fired.append(i * 30 / 60) }
    check(fired == [50, 100], "reminders at 50 and 100 min, got \(fired)")
    _ = breakTick(&b, idle: 400, now: a.addingTimeInterval(7000), mins: 50)  // a 5+ min break resets the block
    check(b.start == nil && b.notified == 0, "idle resets")
    _ = breakTick(&b, idle: 1, now: a.addingTimeInterval(7030), mins: 50)
    _ = breakTick(&b, idle: 2, now: a.addingTimeInterval(7030 + 4000), mins: 50)  // Mac slept, woken by a key press: new block
    check(b.start == a.addingTimeInterval(7030 + 4000 - 2) && b.notified == 0, "sleep resets")
    print("ok")
}

// MARK: - App

final class Act { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f } }

final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)  // strong ref, or it vanishes
    var store = Store()
    var loadError: String?
    var lastError: String?
    var days = 3650  // first refresh backfills everything macOS still has; later ones only need the recent week
    var todaySpan: (Date, Date)?
    var todayPaused: TimeInterval = 0  // paused time between today's first and last activity
    var block = Block()
    var notifOK: Bool?  // nil until the permission prompt is answered
    var window: NSWindow?
    var web: WKWebView?

    override init() {
        super.init()
        do { store = try loadStore() } catch { loadError = error.localizedDescription }
        let sub = NSMenu(), main = NSMenu(), top = NSMenuItem()  // minimal main menu so ⌘W / ⌘Q work while the window is up
        sub.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        sub.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        top.submenu = sub
        main.addItem(top)
        NSApp.mainMenu = main
        let nc = UNUserNotificationCenter.current()
        nc.delegate = self
        nc.requestAuthorization(options: [.alert, .sound]) { ok, _ in DispatchQueue.main.async { self.notifOK = ok; self.render() } }
        refresh()
        Timer.scheduledTimer(withTimeInterval: refreshSecs, repeats: true) { [weak self] _ in self?.refresh() }
        Timer.scheduledTimer(withTimeInterval: tickSecs, repeats: true) { [weak self] _ in self?.tick() }
    }

    // MARK: notifications

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])  // otherwise banners are suppressed while our own window is frontmost
    }

    func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func tick() {
        if store.pausedAt != nil || store.leave.contains(keyFmt.string(from: Date())) { block = Block(); return }  // paused or on leave: not working, so no break reminders and a fresh block on resume
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if breakTick(&block, idle: idle, now: Date(), mins: store.config.breakMins), notifOK == true, let st = block.start {
            notify("Time for a break", "You've been going for \(Int(Date().timeIntervalSince(st) / 60)) minutes. Stand up, stretch, look away for 5.")
        }
    }

    func alerts() {
        guard notifOK == true else { return }  // not marking as sent while undecided, so the next refresh retries
        let now = Date(), tk = keyFmt.string(from: now), secs = Double(store.days[tk] ?? 0), cfg = store.config
        guard !store.leave.contains(tk) else { return }
        if secs >= Double(cfg.goalHours * 3600), store.state["goalDay"] != tk {
            store.state["goalDay"] = tk
            notify("Goal reached 🎉", "\(hm(secs)) of screen time today, \(cfg.goalHours)h goal done.")
        }
        if cfg.summaryHour > 0, cal.component(.hour, from: now) >= cfg.summaryHour, secs > 0, store.state["summaryDay"] != tk {
            store.state["summaryDay"] = tk
            let d = store.detail[tk]
            let top = (d?.apps.sorted { $0.value > $1.value }.prefix(3).map { "\(name($0.key)) \(hm(Double($0.value)))" } ?? []).joined(separator: ", ")
            notify("Today: \(hm(secs)) of \(cfg.goalHours)h", [top.isEmpty ? nil : "Top: " + top, d.map { "Longest block \(hm(Double($0.longest)))" }].compactMap { $0 }.joined(separator: " · "))
        }
    }

    // MARK: data

    func name(_ id: String) -> String { store.names[id] ?? id.split(separator: ".").last.map(String.init) ?? id }

    func refresh() {  // ponytail: sqlite3 runs on the main thread, ~100ms; move to a queue if it ever lags the menu
        if let e = loadError { lastError = e; return render() }
        rollPause()
        do {
            let segs = cut(segments(try readRows(days: days)), pauseIntervals())
            let (totals, detail) = aggregate(segs)
            merge(&store, totals: totals, detail: detail)
            for id in Set(detail.values.flatMap { $0.apps.keys }) where store.names[id] == nil {
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                store.names[id] = url?.deletingPathExtension().lastPathComponent ?? id.split(separator: ".").last.map(String.init) ?? id
            }
            let tk = keyFmt.string(from: Date()), today = segs.filter { keyFmt.string(from: $0.start) == tk }
            todaySpan = today.first.map { ($0.start, today.last!.end) }
            todayPaused = todaySpan.map { pausedWithin(pauseIntervals(), $0.0, $0.1) } ?? 0
            days = daysBack
            alerts()
            try saveStore(store)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        render()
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

    // MARK: menu

    @objc func run(_ s: NSMenuItem) { (s.representedObject as? Act)?.f() }

    func mi(_ title: String, checked: Bool = false, _ f: (() -> Void)? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: f == nil ? nil : #selector(run(_:)), keyEquivalent: "")
        i.target = self
        i.state = checked ? .on : .off
        if let f { i.representedObject = Act(f) }
        return i
    }

    func choice(_ title: String, _ cur: Int, _ opts: [(String, Int)], _ set: @escaping (Int) -> Void) -> NSMenuItem {
        let top = NSMenuItem(title: "\(title): \(opts.first { $0.1 == cur }?.0 ?? "\(cur)")", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (label, v) in opts { sub.addItem(mi(label, checked: v == cur) { set(v); self.saveRender() }) }
        top.submenu = sub
        return top
    }

    func category(_ id: String) -> String { store.config.focus.contains(id) ? "focus" : store.config.distraction.contains(id) ? "distraction" : "neutral" }

    func appItem(_ id: String, _ secs: Int) -> NSMenuItem {
        let mark = ["focus": " 🟦", "distraction": " 🟧", "neutral": ""][category(id)]!
        let top = NSMenuItem(title: "\(name(id))  \(hm(Double(secs)))\(mark)", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (label, cat) in [("Focus", "focus"), ("Distraction", "distraction"), ("Neutral", "neutral")] {
            sub.addItem(mi(label, checked: category(id) == cat) {
                self.store.config.focus.removeAll { $0 == id }
                self.store.config.distraction.removeAll { $0 == id }
                if cat == "focus" { self.store.config.focus.append(id) }
                if cat == "distraction" { self.store.config.distraction.append(id) }
                self.saveRender()
            })
        }
        top.submenu = sub
        return top
    }

    func render() {
        let now = Date(), tk = keyFmt.string(from: now), cfg = store.config
        let secs = Double(store.days[tk] ?? 0), goal = Double(cfg.goalHours * 3600), d = store.detail[tk]
        let paused = store.pausedAt.map { Date(timeIntervalSince1970: $0) }, onLeave = store.leave.contains(tk)
        item.button?.title = lastError != nil ? "🖥 ⚠️" : onLeave ? "🌴 Leave" : paused != nil ? "⏸ \(hm(secs))/\(cfg.goalHours)h" : secs >= goal ? "✅ \(hm(secs))" : "🖥 \(hm(secs))/\(cfg.goalHours)h"
        var lines: [NSMenuItem] = []
        if let e = lastError {
            // sqlite3 reports a TCC denial as "unable to open database" / "authorization denied"
            let fda = ["unable to open", "authoriz", "not permitted"].contains { e.contains($0) }
            lines.append(mi(fda ? "⚠️ Needs Full Disk Access" : "Error: \(e)"))
            if fda { lines.append(mi("Open Full Disk Access settings…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }) }
        }
        lines.append(mi("Today  \(hm(secs)) of \(cfg.goalHours)h  (\(Int(secs / goal * 100))%)"))
        let fmt = DateFormatter()
        fmt.dateFormat = "h:mm a"
        let sod = cal.startOfDay(for: now), pausedToday = pausedWithin(pauseIntervals(), sod, now)
        if onLeave {
            lines.append(mi("🌴 Today is marked as leave, not counted anywhere"))
        } else if let p = paused {
            lines.append(mi("⏸ Paused since \(fmt.string(from: p)), time is not counted"))
        } else if secs >= goal {
            lines.append(mi("Goal reached 🎉"))
        } else if let f = projectedFinish(secs: secs, goal: goal, span: todaySpan, paused: todayPaused) {
            lines.append(mi(cal.isDateInToday(f) ? "On pace to reach \(cfg.goalHours)h around \(fmt.string(from: f))" : "Not on pace to reach \(cfg.goalHours)h today"))
        }
        if let d, d.longest > 0 { lines.append(mi("Longest block \(hm(Double(d.longest)))  ·  \(d.switches) app switches")) }
        if paused == nil, pausedToday >= 60 { lines.append(mi("Paused today: \(hm(pausedToday)), not counted")) }
        if notifOK == false { lines.append(mi("⚠️ Notifications are off (System Settings → Notifications)")) }
        lines.append(.separator())
        lines.append(mi(paused != nil ? "▶ Resume tracking" : "⏸ Pause tracking (for today)") { self.setPaused(paused == nil) })
        let lv = NSMenuItem(title: "🌴 Leave days (left out of stats)", action: nil, keyEquivalent: "")
        let lvMenu = NSMenu(), lf = DateFormatter()
        lf.dateFormat = "EEE MMM dd"
        for i in -7...21 {  // a week back for forgotten ones, three weeks ahead for planned leave
            let day = cal.date(byAdding: .day, value: i, to: now)!, k = keyFmt.string(from: day)
            lvMenu.addItem(mi(lf.string(from: day) + (i == 0 ? "  (today)" : ""), checked: store.leave.contains(k)) { self.toggleLeave(k) })
        }
        lv.submenu = lvMenu
        lines.append(lv)
        lines.append(.separator())

        let apps = NSMenuItem(title: "Top apps today", action: nil, keyEquivalent: "")
        let appMenu = NSMenu()
        for (id, s) in (d?.apps ?? [:]).sorted(by: { $0.value > $1.value }).prefix(8) { appMenu.addItem(appItem(id, s)) }
        if appMenu.items.isEmpty { appMenu.addItem(mi("No app data yet")) }
        apps.submenu = appMenu
        lines.append(apps)

        let week = NSMenuItem(title: "Last 7 days", action: nil, keyEquivalent: "")
        let weekMenu = NSMenu(), f = DateFormatter()
        f.dateFormat = "EEE MMM dd"
        for i in 0..<daysBack {
            let day = cal.date(byAdding: .day, value: -i, to: now)!
            let dk = keyFmt.string(from: day)
            weekMenu.addItem(mi("\(f.string(from: day))   " + (store.leave.contains(dk) ? "🌴 leave" : hm(Double(min(store.days[dk] ?? 0, 86400))))))
        }
        week.submenu = weekMenu
        lines.append(week)
        lines.append(.separator())

        lines.append(choice("Daily goal", cfg.goalHours, [6, 7, 8, 9, 10].map { ("\($0)h", $0) }) { self.store.config.goalHours = $0 })
        let brk = choice("Break reminder", cfg.breakMins, [("Off", 0), ("every 30 min", 30), ("every 50 min", 50), ("every 90 min", 90)]) { self.store.config.breakMins = $0 }
        brk.submenu?.addItem(.separator())
        brk.submenu?.addItem(mi("Send test notification") { self.notify("Screen Time Bar", "Notifications are working.") })
        lines.append(brk)
        lines.append(choice("Daily summary", cfg.summaryHour, [("Off", 0), ("5 PM", 17), ("6 PM", 18), ("7 PM", 19)]) { self.store.config.summaryHour = $0 })
        lines.append(.separator())
        lines.append(mi("Export CSV to Desktop") { self.exportCSV() })
        let dash = mi("📊 Open dashboard") { self.openDashboard() }
        dash.keyEquivalent = "d"
        lines.append(dash)
        let quit = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        lines.append(quit)

        let menu = NSMenu()
        for l in lines { menu.addItem(l) }
        item.menu = menu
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
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            lastError = "CSV export failed: \(error.localizedDescription)"
            render()
        }
    }

    func openDashboard() {
        refresh()
        guard let src = Bundle.main.url(forResource: "dashboard", withExtension: "html") else { return }
        let dst = URL(fileURLWithPath: dataDir + "/dashboard.html")  // beside history.js so its relative <script src> works
        try? FileManager.default.removeItem(at: dst)
        try? FileManager.default.copyItem(at: src, to: dst)
        if window == nil {
            let w = WKWebView(frame: .zero), win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            win.title = "Screen Time"
            win.contentView = w
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.center()
            web = w
            window = win
        }
        // ponytail: the page is a snapshot, re-opening reloads it; push live updates into the page if that ever matters
        if web?.url == dst { web?.reloadFromOrigin() } else { web?.loadFileURL(dst, allowingReadAccessTo: URL(fileURLWithPath: dataDir)) }
        NSApp.setActivationPolicy(.regular)  // a Dock icon only while the window is open
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) { NSApp.setActivationPolicy(.accessory) }

    // launching the app again (Spotlight/Finder) opens the dashboard instead of doing nothing
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDashboard()
        return false
    }
}

if CommandLine.arguments.contains("--test") {
    selfTest()
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)  // no Dock icon
let controller = Controller()
app.delegate = controller
app.run()
