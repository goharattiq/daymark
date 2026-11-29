import AppKit
import SwiftUI
import UserNotifications
import WidgetKit

let brandName = "Daymark"
let daysBack = 7
let refreshSecs: TimeInterval = 60
let tickSecs: TimeInterval = 30
let idleGap: TimeInterval = 300  // 5 min without input or app usage = a break, ends a focus block
let db = NSHomeDirectory() + "/Library/Application Support/Knowledge/knowledgeC.db"
// never write inside the signed .app. Keeps the app's original name so existing history is still found after the rename
let dataDir = NSHomeDirectory() + "/Library/Application Support/Screen Time Bar"
let histPath = dataDir + "/history.js"  // our only store. JSON behind a JS prefix (from when an HTML page read it); kept so existing files still load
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

func hms(_ secs: Int) -> String { String(format: "%d:%02d:%02d", secs / 3600, secs / 60 % 60, secs % 60) }

/// Pace-based finish time: remaining work at today's active rate (first to last activity). nil until ~30 min of data.
func projectedFinish(secs: Double, goal: Double, span: (Date, Date)?, paused: TimeInterval = 0) -> Date? {
    guard let (a, b) = span, secs >= 1800, secs < goal else { return nil }
    let rate = min(1, secs / max(1, b.timeIntervalSince(a) - paused))  // paused time is not slow work
    return b.addingTimeInterval((goal - secs) / rate)
}

// MARK: - Dashboard figures (pure, so the self-check covers them)

/// Calendar weekday is 1 = Sunday … 7 = Saturday.
func isWeekend(_ d: Date) -> Bool { [1, 7].contains(cal.component(.weekday, from: d)) }

struct DayRec { let k: String, d: Date, off: Bool, secs: Double, det: Detail? }

/// Every calendar day from the first record to today. Gaps are 0; leave days are kept (marked) but carry no time and no detail.
func dayRecords(_ s: Store, today: Date) -> [DayRec] {
    guard let first = s.days.keys.min(), var d = keyFmt.date(from: first) else { return [] }
    let end = cal.startOfDay(for: today), leave = Set(s.leave)
    var out: [DayRec] = []
    while d <= end {
        let k = keyFmt.string(from: d), off = leave.contains(k)
        out.append(DayRec(k: k, d: d, off: off, secs: off ? 0 : Double(s.days[k] ?? 0), det: off ? nil : s.detail[k]))
        d = cal.date(byAdding: .day, value: 1, to: d)!
    }
    return out
}

struct AppStat: Identifiable { let id: String, secs: Double }

struct Figures {
    var total = 0.0, active = 0, activeWeekdays = 0
    var withDetail = 0, appSecs = 0.0, switches = 0, best = 0, bestDay: Date?  // app figures come only from days that carry detail
    var focus = 0.0, distraction = 0.0
    var apps: [AppStat] = []
    var hours = [Double](repeating: 0, count: 24)  // average seconds per hour of day, over the days with detail
    var avgDays: Int { activeWeekdays > 0 ? activeWeekdays : active }  // active Mon–Fri days; all active days when the range is only weekends
    var average: Double { avgDays > 0 ? total / Double(avgDays) : 0 }
    var switchesPerHour: Double? { appSecs > 0 ? Double(switches) / (appSecs / 3600) : nil }
    var focusShare: Double? { focus + distraction > 0 ? focus / appSecs : nil }
}

func figures(_ scope: [DayRec], cfg: Config) -> Figures {
    var f = Figures(), apps: [String: Double] = [:]
    for r in scope {
        f.total += r.secs
        if r.secs > 0 {
            f.active += 1
            if !isWeekend(r.d) { f.activeWeekdays += 1 }
        }
        guard let d = r.det, !d.apps.isEmpty else { continue }
        f.withDetail += 1
        for (id, v) in d.apps {
            let s = Double(v)
            apps[id, default: 0] += s
            f.appSecs += s
            if cfg.focus.contains(id) { f.focus += s } else if cfg.distraction.contains(id) { f.distraction += s }
        }
        for (h, s) in d.hours.prefix(24).enumerated() { f.hours[h] += Double(s) }
        f.switches += d.switches
        if d.longest > f.best { f.best = d.longest; f.bestDay = r.d }
    }
    f.hours = f.hours.map { $0 / Double(max(1, f.withDetail)) }
    f.apps = apps.map { AppStat(id: $0.key, secs: $0.value) }.sorted { $0.secs > $1.secs }
    return f
}

/// Consecutive days at goal, ending today. Weekends count when hit but never break it, today may still get there, leave is skipped.
func streak(_ all: [DayRec], goal: Double) -> Int {
    var n = 0
    for (i, r) in all.enumerated().reversed() where !r.off {
        if r.secs >= goal { n += 1 } else if !isWeekend(r.d) && i != all.count - 1 { break }
    }
    return n
}

/// Windows for the change chips: the last n full days (today is still running) and the n days before. nil when history is shorter.
func chipWindows(_ all: [DayRec], n: Int) -> (cur: [DayRec], prev: [DayRec])? {
    let full = all.dropLast()
    guard n > 0, full.count >= 2 * n else { return nil }
    return (Array(full.suffix(n)), Array(full.dropLast(n).suffix(n)))
}

enum Better { case higher, lower }
/// change is in percent, or in percentage points for a share. good is nil when the change is flat (under half a unit).
struct Delta { var change: Double, good: Bool? }
func delta(_ cur: Double?, _ prev: Double?, better: Better, points: Bool = false) -> Delta? {
    guard let c = cur, let p = prev, p > 0 else { return nil }
    let ch = points ? (c - p) * 100 : (c - p) / p * 100
    return Delta(change: ch, good: abs(ch) < 0.5 ? nil : (ch > 0) == (better == .higher))
}

func niceStep(_ mx: Double) -> Double { [0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500].first { (mx / $0).rounded(.up) <= 5 } ?? 1000 }
func hour12(_ h: Int) -> String { "\(h % 12 == 0 ? 12 : h % 12)\(h < 12 ? "a" : "p")" }
func dashFmt(_ f: String) -> DateFormatter { let d = DateFormatter(); d.dateFormat = f; return d }
let dayShort = dashFmt("EEE d"), dayMon = dashFmt("MMM d"), dayLong = dashFmt("EEE, d MMM yyyy"), monthFmt = dashFmt("MMM yyyy"), dayMonth = dashFmt("d MMM")

enum DashRange: String, CaseIterable, Identifiable {
    case d7 = "7 days", d14 = "14 days", d30 = "30 days", all = "All days", month = "By month"
    var id: String { rawValue }
    var days: Int? { [.d7: 7, .d14: 14, .d30: 30][self] }
}

struct DashRow: Identifiable {
    let id: String, date: Date, label: String, long: String, secs: Double, active: Int, leave: Bool
    var hours: Double { secs / 3600 }
    var avg: Double { active > 0 ? secs / Double(active) : 0 }
}

struct DashData {
    var all: [DayRec] = [], scope: [DayRec] = [], rows: [DashRow] = []
    var month = false, scopeName = ""
    var fig = Figures(), streak = 0, hit = 0, weekdays = 0
    var week = 0.0, weekGoal = 0.0, weekLeave = 0
    var chips: [String: Delta] = [:]
}

func dashData(_ s: Store, _ r: DashRange, now: Date) -> DashData {
    var o = DashData()
    let goal = Double(s.config.goalHours * 3600), sod = cal.startOfDay(for: now)
    o.all = dayRecords(s, today: now)
    guard !o.all.isEmpty else { return o }
    o.month = r == .month
    o.scopeName = r.days.map { "last \($0) days" } ?? "all days"
    if o.month {
        var order: [String] = [], by: [String: (d: Date, secs: Double, wk: Int, any: Int)] = [:]
        for d in o.all {
            let k = String(d.k.prefix(7))
            if by[k] == nil { order.append(k); by[k] = (d.d, 0, 0, 0) }
            by[k]!.secs += d.secs
            if d.secs > 0 { by[k]!.any += 1; if !isWeekend(d.d) { by[k]!.wk += 1 } }
        }
        o.rows = order.map { k in
            let m = by[k]!, l = monthFmt.string(from: m.d)
            return DashRow(id: k, date: m.d, label: l, long: l, secs: m.secs, active: m.wk > 0 ? m.wk : m.any, leave: false)
        }
        o.scope = o.all
    } else {
        let n = r.days ?? o.all.count
        o.scope = Array(o.all.suffix(n))
        o.rows = o.scope.map { d in
            DashRow(id: d.k, date: d.d, label: (n <= 14 ? dayShort : dayMon).string(from: d.d), long: dayLong.string(from: d.d) + (d.off ? " · leave" : ""),
                    secs: d.secs, active: d.secs > 0 ? 1 : 0, leave: d.off)
        }
    }
    o.fig = figures(o.scope, cfg: s.config)
    o.streak = streak(o.all, goal: goal)
    let wd = o.scope.filter { !isWeekend($0.d) && !$0.off }
    o.weekdays = wd.count
    o.hit = wd.filter { $0.secs >= goal }.count
    let monday = cal.date(byAdding: .day, value: -((cal.component(.weekday, from: now) + 5) % 7), to: sod)!, saturday = cal.date(byAdding: .day, value: 5, to: monday)!
    o.week = o.all.filter { $0.d >= monday }.reduce(0) { $0 + $1.secs }
    o.weekLeave = Set(s.leave).compactMap { keyFmt.date(from: $0) }.filter { $0 >= monday && $0 < saturday }.count
    o.weekGoal = goal * Double(max(1, 5 - o.weekLeave))
    if let n = r.days, let w = chipWindows(o.all, n: n) {
        let c = figures(w.cur, cfg: s.config), p = figures(w.prev, cfg: s.config)
        o.chips["total"] = delta(c.total, p.total, better: .higher)
        o.chips["avg"] = delta(c.average, p.average, better: .higher)
        if c.withDetail > 0 && p.withDetail > 0 {  // app figures need app data on both sides
            o.chips["block"] = delta(Double(c.best), Double(p.best), better: .higher)
            o.chips["switch"] = delta(c.switchesPerHour, p.switchesPerHour, better: .lower)
            o.chips["focus"] = delta(c.focusShare, p.focusShare, better: .higher, points: true)
        }
    }
    return o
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
    check(hm(3 * 3600 + 5 * 60) == "3h 05m" && hms(3725) == "1:02:05", "formatting")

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

    // dashboard figures. 1 Oct 2026 is a Thursday, so the 3rd and 4th are the weekend
    check(!isWeekend(t(2, 9)) && isWeekend(t(3, 9)) && isWeekend(t(4, 9)) && !isWeekend(t(5, 9)), "weekend is Sat/Sun")
    var w = Store()
    for (d, h) in [(1, 9.0), (2, 9), (4, 1), (5, 9), (6, 9), (7, 2)] { w.days[keyFmt.string(from: t(d, 12))] = Int(h * 3600) }
    w.leave = [keyFmt.string(from: t(5, 12))]
    w.detail[keyFmt.string(from: t(5, 12))] = Detail(apps: ["A": 9 * 3600], longest: 9000)
    let recs = dayRecords(w, today: t(7, 15))
    check(recs.count == 7 && recs[2].secs == 0 && recs[4].off && recs[4].secs == 0 && recs[4].det == nil, "day records: gaps are 0, leave carries nothing")
    check(streak(recs, goal: 8 * 3600) == 3, "streak skips leave and weekends, today can still get there, got \(streak(recs, goal: 8 * 3600))")
    let fg = figures(recs, cfg: Config())
    check(fg.total == 30 * 3600 && fg.avgDays == 4 && fg.average == 7.5 * 3600 && fg.withDetail == 0, "figures leave out leave days: \(fg.total) over \(fg.avgDays)")
    check(figures(Array(recs[2...3]), cfg: Config()).average == 3600, "weekend-only range averages over its active days")
    let cw = chipWindows(recs, n: 3)
    check(cw?.cur.map(\.k) == ["2026-10-04", "2026-10-05", "2026-10-06"] && cw?.prev.first?.k == "2026-10-01" && chipWindows(recs, n: 4) == nil,
          "chips compare full days, today left out, too-short history gives none")
    check(delta(2, 1, better: .lower)?.good == false && delta(2, 1, better: .higher)?.good == true && delta(1, 0, better: .higher) == nil
          && delta(1.002, 1, better: .higher)?.good == nil && abs((delta(0.5, 0.4, better: .higher, points: true)?.change ?? 0) - 10) < 1e-9, "delta direction and units")
    check(fixFor("Error: unable to open database file") == .fullDiskAccess && fixFor("authorization denied") == .fullDiskAccess
          && fixFor(exportFailed + ": Operation not permitted") == .export && fixFor("database is locked") == .retry, "error kinds pick the right fix")
    check(sentence("Disk full.") == "Disk full." && sentence("Disk full") == "Disk full." && catName("neutral") == "Neutral", "copy helpers")
    // widget snapshot and face. t(1, h, m) is 1 Oct 2026; tf formats like the menu but fixed to en_US
    let tf: (Date) -> String = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h:mm a"; return f.string(from: $0) }
    let now = t(1, 14, 31), ep = { (d: Date) in d.timeIntervalSince1970 }
    let base = Snapshot(day: "2026-10-01", secs: 5 * 3600 + 7 * 60, goalHours: 8, finish: ep(t(1, 17, 40)), pausedAt: nil, leave: false, problem: nil, asOf: ep(now))
    check(decodeSnapshot(try! JSONEncoder().encode(base)) == base && decodeSnapshot(Data("{\"day\":".utf8)) == nil, "snapshot round-trip, garbage is nil")
    let fc = face(base, now: now, time: tf)
    check(fc == Face(hours: "5h 07m", goal: "of 8h", frac: (5 * 3600 + 7 * 60) / 28800.0, done: false, reached: false, line: "Goal around 5:40 PM", asOf: "as of 2:31 PM",
                     spoken: "5 hours 7 minutes of 8 hours. Goal around 5:40 PM. As of 2:31 PM."), "on pace face \(fc)")
    var sn = base
    sn.finish = nil; check(face(sn, now: now, time: tf).line == "Estimate after 30 min", "no estimate yet")
    sn.finish = ep(t(2, 0, 30)); check(face(sn, now: now, time: tf).line == "Not on pace for 8h today", "estimate after midnight")
    sn = base; sn.secs = 9 * 3600
    let over = face(sn, now: now, time: tf)
    check(over.done && over.reached && over.line == "Goal reached ✓" && over.frac! > 1, "past the goal")
    check(over.spoken.contains("Goal reached.") && !over.spoken.contains("✓"), "VoiceOver doesn't read the tick: \(over.spoken)")
    sn = base; sn.pausedAt = ep(t(1, 13, 10)); check(face(sn, now: now, time: tf).line == "Paused since 1:10 PM", "paused")
    sn.leave = true
    let lv = face(sn, now: now, time: tf)
    check(lv.hours == "Leave" && lv.goal == "" && lv.frac == nil && lv.line == "Leave day, not counted", "leave beats paused, no ring")
    sn = base; sn.day = "2026-09-30"
    let st = face(sn, now: now, time: tf)
    check(st.hours == "0h 00m" && st.frac == 0 && st.line == "Daymark hasn't updated today" && st.asOf == nil, "yesterday's hours never shown as today's")
    check(face(nil, now: now, time: tf) == Face(hours: "0h 00m", goal: "", frac: 0, done: false, reached: false, line: "Daymark hasn't updated today", asOf: nil,
                                                 spoken: "0 hours 0 minutes. Daymark hasn't updated today."), "no snapshot")
    sn = base; sn.problem = "Daymark can't read Screen Time"
    check(face(sn, now: now, time: tf).line == "Daymark can't read Screen Time" && face(sn, now: now, time: tf).hours == "5h 07m", "problem keeps today's hours")
    sn.day = "2026-09-30"; check(face(sn, now: now, time: tf).line == "Daymark can't read Screen Time", "problem beats stale")
    // the goal-reached styling follows the line shown, not the ring: a warning must never look like success
    sn = base; sn.secs = 9 * 3600; sn.pausedAt = ep(t(1, 13, 10))
    let pausedOver = face(sn, now: now, time: tf)
    check(pausedOver.done && !pausedOver.reached && pausedOver.line == "Paused since 1:10 PM", "paused after the goal isn't styled as reached")
    sn = base; sn.secs = 9 * 3600; sn.problem = "Daymark can't read Screen Time"
    let problemOver = face(sn, now: now, time: tf)
    check(problemOver.done && !problemOver.reached && problemOver.line == "Daymark can't read Screen Time", "a problem after the goal isn't styled as reached")
    // an "as of" time from an earlier day is never shown beside today's date
    sn = base; sn.problem = "Daymark can't read Screen Time"; sn.asOf = ep(t(1, 14, 31).addingTimeInterval(-86400))
    let oldRead = face(sn, now: now, time: tf)
    check(oldRead.asOf == nil && oldRead.line == "Daymark can't read Screen Time", "yesterday's read has no as-of time")
    // reloads: only on state changes; figures ride the widget's own 15-minute refresh
    var nx = base; nx.secs += 60; nx.asOf = ep(now) + 60
    check(needsReload(nil, base) && !needsReload(base, base), "first reload, no change")
    nx.finish = ep(t(1, 18, 0))
    check(!needsReload(base, nx), "figure-only changes (secs, finish, asOf) leave it to the widget's own refresh")
    let changes: [(inout Snapshot) -> Void] = [{ $0.goalHours = 7 }, { $0.pausedAt = 1 }, { $0.leave = true }, { $0.problem = "x" }, { $0.day = "2026-10-02" }, { $0.secs = 8 * 3600 }]
    for change in changes {
        var c = base; change(&c)
        check(needsReload(base, c), "state change reloads at once: \(c)")
    }
    check(widgetProblem(nil) == nil && widgetProblem(Issue(title: "Daymark can't read Screen Time", detail: "", fix: .fullDiskAccess)) == "Daymark can't read Screen Time"
          && widgetProblem(Issue(title: "The CSV wasn't saved", detail: "", fix: .export)) == nil, "export failures stay off the widget")
    print("ok")
}

// MARK: - Look (one palette for the menu bar, the menu and the dashboard window)

func rgb(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1) }
func dyn(_ light: UInt32, _ dark: UInt32) -> NSColor {
    NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
}
let blue = dyn(0x2a78d6, 0x3987e5), orange = dyn(0xeb6834, 0xd95926), good = rgb(0x0ca30c)
let pageColor = dyn(0xf3f3f0, 0x0f0f0e)  // dashboard page wash, laid over the window's vibrancy
let blueHover = dyn(0x5598e7, 0x6da7ec)
// ink: the same hues for small text, darker in light mode and lighter in dark mode. Measured against the rendered glass cards
// (about #e9e6e2 light, #312e2d dark) including a chip's 14% tint, each is at least 4.9:1 (WCAG AA needs 4.5). Fills, bars and icons keep the base colours.
let goodInk = dyn(0x006300, 0x4cd04c), orangeInk = dyn(0x963410, 0xf7a27c), blueInk = dyn(0x1b52a0, 0x86b8f2)
/// Grey text and icons. macOS's secondaryLabelColor (black at 50%) measures 3.8:1 on the light glass, so light mode uses
/// black at 60% (about 5.4:1). Dark mode keeps the system colour, which already measures 5.2:1. Grey fills keep Color.secondary.
let secondaryInk = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .secondaryLabelColor : NSColor.black.withAlphaComponent(0.6) }
let subtle = Color(nsColor: secondaryInk)

/// VoiceOver announcement for a change that happens away from where focus is (macOS 12 API).
func announce(_ text: String) {
    NSAccessibility.post(element: NSApp.mainWindow ?? NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
}

/// One name per category everywhere: the pickers, the legends and the rows.
func catName(_ c: String) -> String { c == "focus" ? "Focus" : c == "distraction" ? "Distraction" : "Neutral" }

/// First SF Symbol name this macOS has, so newer symbols fall back to older ones on macOS 12.
func symName(_ names: String...) -> String { names.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? names.last! }
func sym(_ names: String...) -> NSImage? {
    for n in names { if let i = NSImage(systemSymbolName: n, accessibilityDescription: nil) { return i } }
    return nil
}

func dot(_ c: NSColor) -> NSImage {
    NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
        c.setFill()
        NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)).fill()
        return true
    }
}

/// Menu bar glyph: a ring that fills toward the daily goal. Template, so it takes the menu bar's own tint.
func ringGlyph(_ frac: Double) -> NSImage {
    let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
        let box = r.insetBy(dx: 1.75, dy: 1.75)
        let track = NSBezierPath(ovalIn: box)
        track.lineWidth = 2
        NSColor.black.withAlphaComponent(0.3).setStroke()
        track.stroke()
        if frac > 0.01 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: NSPoint(x: r.midX, y: r.midY), radius: box.width / 2, startAngle: 90, endAngle: 90 - 360 * CGFloat(min(1, frac)), clockwise: true)
            arc.lineWidth = 2
            arc.lineCapStyle = .round
            NSColor.black.setStroke()
            arc.stroke()
        }
        return true
    }
    img.isTemplate = true
    return img
}

/// The brand mark, drawn flat: the day's ring with an orange marker at its head, on a blue squircle. The menu header uses it, and build.sh
/// falls back to it for the app icon when Xcode's actool isn't there to compile the layered AppIcon.icon (same geometry, keep them in step).
/// `margin` keeps the macOS icon grid (artwork 80% of the canvas).
func appIcon(_ side: CGFloat, margin: Bool = true) -> NSImage {
    NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
        let body = margin ? r.insetBy(dx: side * 0.1, dy: side * 0.1) : r, w = body.width
        let shape = NSBezierPath(roundedRect: body, xRadius: w * 0.225, yRadius: w * 0.225)
        if margin {
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.25)
            sh.shadowBlurRadius = w * 0.03
            sh.shadowOffset = NSSize(width: 0, height: -w * 0.012)
            sh.set()
            rgb(0x2940db).setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGradient(starting: rgb(0x599eff), ending: rgb(0x2940db))!.draw(in: shape, angle: -90)
        let c = NSPoint(x: body.midX, y: body.midY), rad = w * 0.238, lw = w * 0.1
        let head: CGFloat = 90 - 292  // the arc runs 292° clockwise from 12 o'clock
        let track = NSBezierPath(ovalIn: NSRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
        track.lineWidth = lw
        NSColor.white.withAlphaComponent(0.22).setStroke()
        track.stroke()
        let arc = NSBezierPath()
        arc.appendArc(withCenter: c, radius: rad, startAngle: 90, endAngle: head, clockwise: true)
        arc.lineWidth = lw
        arc.lineCapStyle = .round
        NSColor.white.setStroke()
        arc.stroke()
        let a = head * .pi / 180, k = w * 0.082
        let mark = NSBezierPath(ovalIn: NSRect(x: c.x + rad * cos(a) - k, y: c.y + rad * sin(a) - k, width: k * 2, height: k * 2))
        NSGradient(starting: rgb(0xffb14d), ending: rgb(0xff7d1f))!.draw(in: mark, angle: -90)
        return true
    }
}

/// PNGs for `iconutil -c icns` (build.sh). Runs before NSApplication starts, so it only draws.
func writeIconset(_ dir: String) throws {
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for pt in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = pt * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw Failure(errorDescription: "bitmap \(px)") }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            appIcon(CGFloat(px)).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
            NSGraphicsContext.restoreGraphicsState()
            guard let png = rep.representation(using: .png, properties: [:]) else { throw Failure(errorDescription: "png \(px)") }
            try png.write(to: URL(fileURLWithPath: "\(dir)/icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
        }
    }
}

// MARK: - Menu header (SwiftUI, display only: every control stays a native menu item)

struct DayBar: Identifiable { let id: String, letter: String, secs: Double, today: Bool, leave: Bool }
struct AppRow: Identifiable { let id: String, name: String, icon: NSImage?, secs: Double, cat: String }

struct Header {
    var date = "", secs = 0.0, goalHours = 8, leave = false
    var lines: [(symbol: String, text: String)] = []
    var week: [DayBar] = [], apps: [AppRow] = []
    var stats: [(label: String, value: String)] = []
    var goal: Double { Double(goalHours * 3600) }
}

/// Bar with a rounded data end and a square baseline.
struct TopRounded: Shape {
    var radius: CGFloat = 3
    func path(in r: CGRect) -> Path {
        let rd = min(radius, r.height, r.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + rd))
        p.addQuadCurve(to: CGPoint(x: r.minX + rd, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - rd, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + rd), control: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

struct Meter: View {
    let frac: Double, color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.2))
                if frac > 0 { Capsule().fill(color).frame(width: max(6, g.size.width * min(1, frac))) }
            }
        }
        .frame(height: 6)
    }
}

struct WeekChart: View {
    let days: [DayBar], goal: Double, goalHours: Int
    let height: CGFloat = 44
    var body: some View {
        let top = max(goal, days.map(\.secs).max() ?? 0) * 1.1, goalY = height * CGFloat(goal / top)
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 6) {
                ZStack(alignment: .bottom) {
                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(days) { d in
                            Group {
                                if d.leave {
                                    Capsule().fill(Color.secondary.opacity(0.35)).frame(height: 3)
                                } else {
                                    TopRounded().fill(Color(nsColor: blue).opacity(d.today ? 1 : 0.4))
                                        .frame(height: d.secs > 0 ? max(2, height * CGFloat(d.secs / top)) : 0)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    Rectangle().fill(Color.primary.opacity(0.5)).frame(height: 1).offset(y: -goalY)
                }
                .frame(height: height)
                Text("\(goalHours)h").font(.system(size: 9)).foregroundColor(subtle).frame(width: 18, alignment: .leading).offset(y: -goalY + 6)
            }
            HStack(spacing: 6) {
                ForEach(days) { d in
                    Text(d.leave ? "–" : d.letter).font(.system(size: 9, weight: d.today ? .bold : .regular))
                        .foregroundColor(d.today ? .primary : subtle).frame(maxWidth: .infinity)
                }
                Color.clear.frame(width: 18, height: 1)
            }
        }
        .accessibilityElement(children: .ignore)  // the bars alone say nothing to VoiceOver: read each day out
        .accessibilityLabel("Last 7 days against the \(goalHours) hour goal")
        .accessibilityValue(days.map { d in
            (keyFmt.date(from: d.id).map { weekdayName.string(from: $0) } ?? d.letter) + " " + (d.leave ? "leave" : hm(d.secs))
        }.joined(separator: ", "))
    }
}
let weekdayName = dashFmt("EEEE")

struct AppList: View {
    let apps: [AppRow]
    var categorised: Bool { apps.contains { $0.cat != "neutral" } }
    func color(_ c: String) -> Color {
        c == "distraction" ? Color(nsColor: orange) : c == "neutral" && categorised ? Color.secondary.opacity(0.55) : Color(nsColor: blue)
    }
    var body: some View {
        let mx = max(1, apps.map(\.secs).max() ?? 1)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(apps) { a in
                HStack(spacing: 8) {
                    Group {
                        if let i = a.icon { Image(nsImage: i).resizable() } else { Image(systemName: "app.dashed").resizable().foregroundColor(subtle) }
                    }
                    .frame(width: 16, height: 16)
                    Text(a.name).font(.system(size: 12)).lineLimit(1).frame(width: 92, alignment: .leading)
                    GeometryReader { g in Capsule().fill(color(a.cat)).frame(width: max(3, g.size.width * CGFloat(a.secs / mx))) }.frame(height: 5)
                    Text(hm(a.secs)).font(.system(size: 11).monospacedDigit()).foregroundColor(subtle).frame(width: 52, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(a.name), \(hm(a.secs))" + (categorised ? ", \(catName(a.cat))" : ""))
            }
            if categorised {  // identity is never colour alone
                HStack(spacing: 12) {
                    ForEach([("Focus", Color(nsColor: blue)), ("Distraction", Color(nsColor: orange)), ("Neutral", Color.secondary.opacity(0.55))], id: \.0) { l in
                        HStack(spacing: 4) { Circle().fill(l.1).frame(width: 6, height: 6); Text(l.0) }
                    }
                }
                .font(.system(size: 10)).foregroundColor(subtle).padding(.leading, 24)
            }
        }
    }
}

struct HeaderView: View {
    let h: Header
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Image(nsImage: appIcon(18, margin: false))
                Text(brandName).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(h.date).font(.system(size: 11)).foregroundColor(subtle)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(h.leave ? "On leave" : hm(h.secs)).font(.system(size: 30, weight: .semibold))
                    if !h.leave {
                        Text("of \(h.goalHours)h").font(.system(size: 13)).foregroundColor(subtle)
                        Spacer()
                        Text("\(Int(h.secs / h.goal * 100))%").font(.system(size: 13, weight: .medium)).foregroundColor(subtle)
                    }
                }
                if !h.leave { Meter(frac: h.secs / h.goal, color: Color(nsColor: h.secs >= h.goal ? good : blue)) }
                ForEach(Array(h.lines.enumerated()), id: \.offset) { _, l in
                    Label { Text(l.text) } icon: { Image(systemName: l.symbol) }.font(.system(size: 12)).foregroundColor(subtle)
                }
            }
            if !h.week.isEmpty { section("Last 7 days") { WeekChart(days: h.week, goal: h.goal, goalHours: h.goalHours) } }
            if !h.apps.isEmpty { section("Top apps today") { AppList(apps: h.apps) } }
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(h.stats.enumerated()), id: \.offset) { i, s in
                    if i > 0 { Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.value).font(.system(size: 13, weight: .semibold))
                        Text(s.label).font(.system(size: 10)).foregroundColor(subtle)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        }
        .padding(EdgeInsets(top: 8, leading: 14, bottom: 6, trailing: 14))
        .frame(width: 300, alignment: .leading)
    }

    func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(subtle).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

// MARK: - Dashboard window (SwiftUI, live: the controller pushes every refresh into DashModel)

/// The one thing that stops the figures being right, and how to fix it. The menu and the dashboard both show this.
struct Issue: Equatable {
    let title: String, detail: String, fix: Fix
    var stale: Bool { fix != .export }  // a failed export leaves the figures current
}

enum Fix: Equatable {
    case fullDiskAccess, notifications, retry, export, showHistory
    var label: String {
        switch self {
        case .fullDiskAccess: return "Open Full Disk Access settings"
        case .notifications: return "Open Notification settings"
        case .retry: return "Try again"
        case .export: return "Export again"
        case .showHistory: return "Show history.js in Finder"
        }
    }
    var symbol: String {
        switch self {
        case .fullDiskAccess, .notifications: return "gearshape"
        case .retry: return "arrow.clockwise"
        case .export: return "square.and.arrow.down"
        case .showHistory: return "folder"
        }
    }
}

let fdaURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
let notificationsURL = URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!
let exportFailed = "CSV export failed"
/// sqlite3 reports a TCC denial as "unable to open database" / "authorization denied".
func needsFullDiskAccess(_ e: String) -> Bool { ["unable to open", "authoriz", "not permitted", "Full Disk Access"].contains { e.contains($0) } }
/// Which fix an error message needs. Export first: a failed CSV write can also say "not permitted", but the Screen Time read is fine.
func fixFor(_ e: String) -> Fix { e.hasPrefix(exportFailed) ? .export : needsFullDiskAccess(e) ? .fullDiskAccess : .retry }
/// What the widget says is wrong: the issue's title while the figures are stale. A failed export leaves them current, so it stays off.
func widgetProblem(_ i: Issue?) -> String? { i.flatMap { $0.stale ? $0.title : nil } }
/// One full stop at the end, whether or not the system message brought its own.
func sentence(_ s: String) -> String { s.hasSuffix(".") ? s : s + "." }

final class DashModel: ObservableObject {
    @Published var store = Store()
    @Published var now = Date()
    @Published var lastRead: Date?  // last successful Screen Time read: drives "Updated …" and the stale warning
    @Published var issue: Issue?
    @Published var notificationsOff = false
    @Published var page = DashPage.overview  // here rather than view state, so the View menu's ⌘1–⌘4 reach it
    @Published var sidebarHidden = UserDefaults.standard.bool(forKey: "sidebarHidden") {
        didSet { UserDefaults.standard.set(sidebarHidden, forKey: "sidebarHidden") }
    }
    /// The close, minimise and zoom buttons, in window points from the top left. The window reports where AppKit put them; this is the macOS 27 spot.
    @Published var windowControls = CGRect(x: 19, y: 19, width: 60, height: 14)
    var icon: (String) -> NSImage? = { _ in nil }
    var refresh: () -> Void = {}
    var fix: (Fix) -> Void = { _ in }
    // controls in the sidebar: the same controller code the menu bar menu calls, so both stay in step
    var setPaused: (Bool) -> Void = { _ in }
    var toggleLeave: (String) -> Void = { _ in }
    var setCategory: (String, String) -> Void = { _, _ in }
    var setConfig: ((inout Config) -> Void) -> Void = { _ in }
    var exportCSV: () -> Void = {}

    func toggleSidebar() {
        let a: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.25)
        withAnimation(a) { sidebarHidden.toggle() }
        announce(sidebarHidden ? "Sidebar hidden" : "Sidebar shown")
    }
}

/// The dashboard's View menu: the sidebar, the pages and refresh, with their shortcuts.
/// The shortcuts live here, not on the sidebar's buttons, so they still work while the sidebar is hidden.
final class ViewMenu: NSObject, NSMenuItemValidation {
    let model: DashModel
    init(_ model: DashModel) { self.model = model }

    func item() -> NSMenuItem {
        let menu = NSMenu(title: "View"), top = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Hide Sidebar", action: #selector(toggleSidebar), keyEquivalent: "s").keyEquivalentModifierMask = [.control, .command]
        menu.addItem(.separator())
        for (i, p) in DashPage.views.enumerated() {
            menu.addItem(withTitle: p.title, action: #selector(show(_:)), keyEquivalent: "\(i + 1)").tag = i
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Refresh", action: #selector(refresh), keyEquivalent: "r")
        for i in menu.items { i.target = self }
        top.submenu = menu
        return top
    }

    @objc func toggleSidebar() { model.toggleSidebar() }
    @objc func show(_ i: NSMenuItem) { model.page = DashPage.views[i.tag] }
    @objc func refresh() { model.refresh() }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(toggleSidebar) { i.title = model.sidebarHidden ? "Show Sidebar" : "Hide Sidebar" }
        if i.action == #selector(show(_:)) { i.state = model.page == DashPage.views[i.tag] ? .on : .off }
        return true
    }
}

let hairline = Color.primary.opacity(0.08)
let accent = Color(nsColor: blue)

/// Behind-window vibrancy: the desktop shows through, blurred, as in Finder or System Settings. Needs a non-opaque window.
struct Vibrancy: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Page backdrop: vibrancy, a wash of the page colour so text stays readable on any wallpaper, and two soft glows for the glass to pick up.
struct Backdrop: View {
    var body: some View {
        ZStack {
            Vibrancy()
            Color(nsColor: pageColor).opacity(0.72)
            RadialGradient(colors: [accent.opacity(0.24), .clear], center: .topLeading, startRadius: 0, endRadius: 640)
            RadialGradient(colors: [Color(nsColor: orange).opacity(0.10), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 680)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// Liquid Glass on macOS 26 and later; before that a material with a lit top edge and a soft shadow.
    @ViewBuilder func glass<S: InsettableShape>(_ shape: S) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1).blendMode(.overlay))
                .shadow(color: .black.opacity(0.08), radius: 18, y: 8)
        }
    }

    /// A dashboard card.
    func panel(_ radius: CGFloat = 22) -> some View {
        frame(maxWidth: .infinity, alignment: .leading).glass(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// Lets the glass show through a Table (macOS 13 and later; older systems keep the table's own background).
    @ViewBuilder func clearTableBackground() -> some View {
        if #available(macOS 13.0, *) {
            tableStyle(.inset(alternatesRowBackgrounds: false)).scrollContentBackground(.hidden)
        } else {
            tableStyle(.inset(alternatesRowBackgrounds: false))
        }
    }
}

func hint(_ s: String) -> some View {
    Text(s).font(.system(size: 12)).foregroundColor(subtle).fixedSize(horizontal: false, vertical: true)
}

/// Empty state: what will appear here, why it is empty, and the one action that fills it, in the place the content will be.
func emptyState(_ symbol: String, _ title: String, _ text: String, action: (label: String, run: () -> Void)? = nil) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Label { Text(title).font(.system(size: 15, weight: .semibold)) } icon: { Image(systemName: symbol).foregroundColor(subtle) }
            .accessibilityAddTraits(.isHeader)
        hint(text)
        if let a = action { Button(a.label) { a.run() }.glassButton().padding(.top, 4) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
}

/// What needs fixing, above everything else on the page: what happened, what it means, and the fix as a button.
struct IssueBanner: View {
    let issue: Issue, act: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18)).foregroundColor(Color(nsColor: orange)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(issue.title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                hint(issue.detail)
            }
            Spacer(minLength: 12)
            Button(action: act) { Label(issue.fix.label, systemImage: issue.fix.symbol) }.glassButton().controlSize(.large)
        }
        .padding(EdgeInsets(top: 18, leading: 22, bottom: 18, trailing: 18))
        .panel()
        .accessibilityElement(children: .contain)
    }
}

/// Change vs the previous period. Arrow and sign give the direction; the word says whether that is good for this figure,
/// so the verdict never rests on colour alone.
struct DeltaChip: View {
    let d: Delta, points: Bool, help: String
    var body: some View {
        let color: Color = d.good.map { Color(nsColor: $0 ? goodInk : orangeInk) } ?? subtle
        let flat = d.good == nil, sign = flat ? "" : d.change > 0 ? "+" : "−"
        let text = sign + String(format: "%.0f", flat ? 0 : abs(d.change)) + (points ? " pts" : "%")
        let verdict = flat ? "no change" : d.good! ? "better" : "worse"
        HStack(spacing: 3) {
            Image(systemName: flat ? "arrow.right" : d.change > 0 ? "arrow.up.right" : "arrow.down.right").font(.system(size: 9, weight: .bold))
            Text(text)
            if !flat { Text(verdict).fontWeight(.medium) }
        }
        .font(.system(size: 11, weight: .semibold).monospacedDigit())
        .foregroundColor(color)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.14)))
        .fixedSize()
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(text), \(verdict). \(help)")
    }
}

struct TileData: Identifiable {
    let id: String, symbol: String, label: String, value: String, hint: String
    var chip: Delta? = nil, points = false, opens: DashPage? = nil  // opens: the page with the detail behind this number
}

struct TileView: View {
    let t: TileData, chipHelp: String, open: (DashPage) -> Void
    var body: some View {
        if let p = t.opens {
            Button { open(p) } label: { content(link: true) }
                .buttonStyle(.plain)
                .help("Open \(p.title)")
                .accessibilityHint("Opens \(p.title)")
        } else {
            content(link: false)
        }
    }

    func content(link: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: t.symbol).symbolRenderingMode(.hierarchical).font(.system(size: 13, weight: .semibold)).foregroundColor(accent)
                    .frame(width: 30, height: 30).background(Circle().fill(accent.opacity(0.14))).accessibilityHidden(true)
                Text(t.label).font(.system(size: 13, weight: .medium)).foregroundColor(subtle)
                if link {
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(subtle).accessibilityHidden(true)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(t.value).font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                if let d = t.chip { DeltaChip(d: d, points: t.points, help: chipHelp) }
            }
            .padding(.top, 12).padding(.bottom, 4)
            hint(t.hint)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .panel()
    }
}

/// Progress toward a goal: a thick ring with round caps, the same idea as the menu bar glyph.
struct Ring: View {
    let frac: Double, color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.16), lineWidth: 12)
            Circle().trim(from: 0, to: CGFloat(min(1, max(0, frac))))
                .stroke(LinearGradient(colors: [color.opacity(0.6), color], startPoint: .top, endPoint: .bottom), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(6)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.6), value: frac)
    }
}

struct GlowMeter: View {
    let frac: Double, color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.16))
                if frac > 0 {
                    Capsule().fill(LinearGradient(colors: [color.opacity(0.65), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(8, g.size.width * CGFloat(min(1, frac))))
                }
            }
        }
        .frame(height: 8)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.6), value: frac)
        .accessibilityHidden(true)  // the card's text already says how far along the week is
    }
}

/// Status is never colour alone: the goal-reached line carries an icon and words.
func goalLine(_ done: Bool, _ text: String) -> some View {
    Group {
        if done { Label(text, systemImage: "checkmark.seal.fill").foregroundColor(Color(nsColor: goodInk)) } else { Text(text).foregroundColor(subtle) }
    }
    .font(.system(size: 12))
}

/// The title of a card that opens a page: the words, then a chevron, read as one link.
func linkTitle(_ t: String) -> some View {
    HStack(spacing: 4) {
        Text(t).font(.system(size: 13, weight: .medium))
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
    }
    .foregroundColor(subtle)
    .accessibilityAddTraits(.isHeader)
}

struct TodayCard: View {
    let secs: Double, goal: Double, goalHours: Int, leave: Bool
    var body: some View {
        let frac = secs / goal, done = frac >= 1
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                linkTitle("Today")
                Text(leave ? "Leave" : hm(secs)).font(.system(size: 50, weight: .semibold, design: .rounded).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                if leave { hint("Not counted in any figure") } else { goalLine(done, done ? "Goal reached · \(goalHours)h" : "\(hm(goal - secs)) to go · \(goalHours)h goal") }
            }
            Spacer(minLength: 0)
            if !leave {
                Ring(frac: frac, color: Color(nsColor: done ? good : blue))
                    .frame(width: 104, height: 104)
                    .overlay(Text("\(Int((frac * 100).rounded()))%").font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit()))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(Int((frac * 100).rounded())) percent of the \(goalHours) hour goal")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }
}

struct WeekCard: View {
    let secs: Double, goal: Double, goalHours: Int, leave: Int
    var body: some View {
        let frac = secs / goal, done = frac >= 1
        VStack(alignment: .leading, spacing: 6) {
            linkTitle("This week")
            Text(hm(secs)).font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            goalLine(done, (done ? "Goal reached · " : "") + "\(Int((frac * 100).rounded()))% of \(goalHours)h" + (leave > 0 ? " · \(leave) leave" : ""))
            Spacer(minLength: 12)
            GlowMeter(frac: frac, color: Color(nsColor: done ? good : blue))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }
}

struct ChartBar: Identifiable { let id: String, label: String, long: String, secs: Double, extra: String?, leave: Bool }

/// Column chart: nice y steps, an optional labelled goal line, max (and last) value labels, thinned x labels, hover readout.
struct ColumnChart: View {
    let bars: [ChartBar], unit: Double, suffix: String, fmt: (Double) -> String
    var goal = 0.0, goalLabel = "", every: Int? = nil, labelLast = false, month = false
    @State private var hover: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct Geo {
        let size: CGSize, n: Int, yMax: Double
        let l: CGFloat = 40, r: CGFloat = 16, t: CGFloat = 22, b: CGFloat = 26
        var iw: CGFloat { max(1, size.width - l - r) }
        var ih: CGFloat { max(1, size.height - t - b) }
        var band: CGFloat { iw / CGFloat(max(1, n)) }
        var barW: CGFloat { max(1, min(26, band - 4)) }
        func y(_ v: Double) -> CGFloat { t + ih - CGFloat(v / yMax) * ih }
        func cx(_ i: Int) -> CGFloat { l + (CGFloat(i) + 0.5) * band }
    }

    var peak: Double { max((bars.map(\.secs).max() ?? 0) / unit, goal) }
    var step: Double { niceStep(peak > 0 ? peak : 1) }

    var body: some View {
        GeometryReader { g in
            let geo = Geo(size: g.size, n: bars.count, yMax: max(step, (peak / step).rounded(.up) * step))
            ZStack(alignment: .topLeading) {
                axes(geo)
                ForEach(bars.indices, id: \.self) { column($0, geo) }
                ForEach(bars.indices, id: \.self) { hit($0, geo) }
                tooltip(geo)
            }
        }
        .frame(height: 240)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hover)
    }

    func height(_ i: Int, _ g: Geo) -> CGFloat { CGFloat(bars[i].secs / unit / g.yMax) * g.ih }

    @ViewBuilder func axes(_ g: Geo) -> some View {
        ForEach(Array(stride(from: 0.0, through: g.yMax + 1e-9, by: step)), id: \.self) { v in
            Rectangle().fill(Color.primary.opacity(v == 0 ? 0.18 : 0.07)).frame(width: g.iw, height: 1).position(x: g.l + g.iw / 2, y: g.y(v))
            Text(String(format: "%g", v) + suffix).font(.system(size: 10).monospacedDigit()).foregroundColor(subtle)
                .frame(width: g.l - 8, alignment: .trailing).position(x: (g.l - 8) / 2, y: g.y(v))
        }
        if goal > 0 {  // reference line: solid, ink, labelled (never a status colour)
            Rectangle().fill(Color.primary.opacity(0.5)).frame(width: g.iw, height: 1).position(x: g.l + g.iw / 2, y: g.y(goal))
            Text(goalLabel).font(.system(size: 10, weight: .semibold)).foregroundColor(subtle)
                .padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(Color.primary.opacity(0.06)))
                .frame(width: g.iw, alignment: .trailing).position(x: g.l + g.iw / 2, y: g.y(goal) - 10)
        }
    }

    @ViewBuilder func column(_ i: Int, _ g: Geo) -> some View {
        let b = bars[i], h = height(i, g), x = g.cx(i), n = bars.count
        let mx = bars.map(\.secs).max() ?? 0, hi = bars.firstIndex { $0.secs == mx } ?? 0
        let gap = every ?? max(1, Int((Double(n) / max(1, (Double(g.iw) / (month ? 90 : 56)).rounded(.down))).rounded(.up)))
        let last = labelLast && i == n - 1 && hi != n - 1 && CGFloat(n - 1 - hi) * g.band >= 56  // else the labels would collide: keep the max
        if b.leave {
            Capsule().fill(Color.secondary.opacity(0.35)).frame(width: g.barW, height: 3).position(x: x, y: g.t + g.ih - 2)
        } else if h >= 1 {
            TopRounded(radius: 6)
                .fill(LinearGradient(colors: [Color(nsColor: blueHover), accent], startPoint: .top, endPoint: .bottom))
                .frame(width: g.barW, height: h)
                .opacity(hover == nil || hover == i ? 1 : 0.45)  // hover brings one column forward
                .position(x: x, y: g.t + g.ih - h / 2)
        }
        if (every != nil ? i : n - 1 - i) % gap == 0 {  // fixed steps count from the first bar (midnight), otherwise from the latest
            Text(b.label).font(.system(size: 10)).foregroundColor(hover == i ? .primary : subtle).fixedSize().position(x: x, y: g.size.height - 9)
        }
        if (i == hi || last) && b.secs > 0 && hover == nil {
            Text(fmt(b.secs)).font(.system(size: 10, weight: .semibold).monospacedDigit()).fixedSize()
                .position(x: min(g.size.width - g.r - 20, max(g.l + 20, x)), y: g.t + g.ih - h - 9)
        }
    }

    func hit(_ i: Int, _ g: Geo) -> some View {
        Color.clear.frame(width: g.band, height: g.ih + g.b).contentShape(Rectangle())
            .onHover { inside in if inside { hover = i } else if hover == i { hover = nil } }
            .accessibilityElement()
            .accessibilityLabel("\(bars[i].long): \(fmt(bars[i].secs))")
            .position(x: g.cx(i), y: g.t + (g.ih + g.b) / 2)  // last: .position fills the parent, so anything after it would cover the whole chart
    }

    @ViewBuilder func tooltip(_ g: Geo) -> some View {
        if let i = hover, i < bars.count {
            let b = bars[i]
            VStack(alignment: .leading, spacing: 2) {
                Text(fmt(b.secs)).font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                Text(b.long).font(.system(size: 11)).foregroundColor(subtle)
                if let e = b.extra { Text(e).font(.system(size: 11)).foregroundColor(subtle) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .glass(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .fixedSize()
            .position(x: min(g.size.width - 90, max(90, g.cx(i))), y: max(26, g.t + g.ih - height(i, g) - 38))
            .allowsHitTesting(false)
        }
    }
}

struct AppsPanel: View {
    let f: Figures, cfg: Config, names: [String: String], icon: (String) -> NSImage?
    var categorised: Bool { f.focus + f.distraction > 0 }
    func cat(_ id: String) -> String { cfg.focus.contains(id) ? "focus" : cfg.distraction.contains(id) ? "distraction" : "neutral" }
    func color(_ c: String) -> Color {
        c == "distraction" ? Color(nsColor: orange) : c == "neutral" && categorised ? Color.secondary.opacity(0.55) : accent
    }

    var body: some View {  // the caller shows the empty state, so there is always at least one app here
        VStack(alignment: .leading, spacing: 10) {
            if categorised {  // identity is never colour alone: a legend, and the category in words on each row
                HStack(spacing: 16) {
                    ForEach(["focus", "distraction", "neutral"], id: \.self) { c in
                        HStack(spacing: 6) { Circle().fill(color(c)).frame(width: 8, height: 8); Text(catName(c)) }
                    }
                }
                .font(.system(size: 12)).foregroundColor(subtle)
                .accessibilityHidden(true)
            }
            let top = Array(f.apps.prefix(10)), mx = max(1, top.first?.secs ?? 1)
            ForEach(top) { row($0, mx) }
            hint((f.apps.count > 10 ? "+\(f.apps.count - 10) more apps. " : "") + "Whole apps only: a browser counts as one app, whatever site is open.")
        }
    }

    func row(_ a: AppStat, _ mx: Double) -> some View {
        let c = cat(a.id), col = color(c), pct = Int((a.secs / max(1, f.appSecs) * 100).rounded())
        let name = names[a.id] ?? a.id.split(separator: ".").last.map(String.init) ?? a.id
        return HStack(spacing: 12) {
            Group {
                if let i = icon(a.id) { Image(nsImage: i).resizable() } else { Image(systemName: "app.dashed").resizable().foregroundColor(subtle) }
            }
            .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.system(size: 13)).lineLimit(1)
                if categorised { Text(catName(c)).font(.system(size: 11)).foregroundColor(subtle) }
            }
            .frame(width: 150, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.05))
                    Capsule().fill(LinearGradient(colors: [col.opacity(0.7), col], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(6, g.size.width * CGFloat(a.secs / mx)))
                }
            }
            .frame(height: 10)
            Text("\(pct)%").font(.system(size: 11).monospacedDigit()).foregroundColor(subtle).frame(width: 34, alignment: .trailing)
            Text(hm(a.secs)).font(.system(size: 12, weight: .medium).monospacedDigit()).frame(width: 64, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .help("\(pct)% of tracked time" + (categorised ? " · " + catName(c) : ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(hm(a.secs)), \(pct)% of tracked time" + (categorised ? ", \(catName(c))" : ""))
    }
}

struct HourRow: Identifiable { let id: Int, long: String, mins: Double }

enum DashPage: String, CaseIterable, Identifiable {
    case overview, apps, activity, history, leave, focus
    var id: String { rawValue }
    static let views: [DashPage] = [.overview, .apps, .activity, .history]
    var title: String {
        switch self {
        case .overview: return "Overview"
        case .apps: return "Apps"
        case .activity: return "Activity"
        case .history: return "History"
        case .leave: return "Leave days"
        case .focus: return "Focus & distraction"
        }
    }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .apps: return "square.stack.3d.up"
        case .activity: return "clock"
        case .history: return "calendar"
        case .leave: return symName("beach.umbrella", "sun.max")
        case .focus: return "scope"
        }
    }
    var ranged: Bool { DashPage.views.contains(self) }
}

extension View {
    /// Glass push button on macOS 26 and later, a bordered one before.
    @ViewBuilder func glassButton() -> some View {
        if #available(macOS 26.0, *) { buttonStyle(.glass) } else { buttonStyle(.bordered) }
    }
}

/// Floating glass sidebar: the dashboard's pages, then the same controls as the menu bar menu.
struct Sidebar: View {
    @ObservedObject var model: DashModel
    @Binding var page: DashPage

    var body: some View {
        let s = model.store, cfg = s.config, today = keyFmt.string(from: model.now)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Image(nsImage: appIcon(30, margin: false)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(brandName).font(.system(size: 15, weight: .semibold))
                    freshness
                }
                Spacer(minLength: 4)
                Button { model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Read Screen Time again now (⌘R). \(brandName) also does this every minute.")
            }
            // the window controls and the sidebar toggle sit on the sidebar, above this row: it starts 14 pt below them
            // (the sidebar starts 8 pt down and pads 10)
            .padding(.horizontal, 8).padding(.top, max(8, model.windowControls.maxY - 4)).padding(.bottom, 14)

            header("Dashboard")
            ForEach(DashPage.views) { nav($0) }

            header("Controls").padding(.top, 14)
            pauseRow(s.pausedAt.map { Date(timeIntervalSince1970: $0) })
            nav(.leave, badge: s.leave.filter { $0 >= today }.count)
            nav(.focus, badge: cfg.focus.count + cfg.distraction.count)
            menuRow("Daily goal", "target", cfg.goalHours, [6, 7, 8, 9, 10].map { ("\($0)h", $0) }, help: "Hours of app time that count as a full day") { c, v in c.goalHours = v }
            // alerts: the condition and the delivery in words on the row itself, editable in place
            let brk = [("Off", 0), ("30 min", 30), ("50 min", 50), ("90 min", 90)], sum = [("Off", 0), ("5 PM", 17), ("6 PM", 18), ("7 PM", 19)]
            menuRow("Breaks", symName("cup.and.saucer", "figure.walk"), cfg.breakMins, brk,
                    detail: cfg.breakMins > 0 ? "Alert after \(cfg.breakMins) min nonstop" : "Off: no break alerts",
                    help: "Break reminder: a notification after this long without a 5 minute break") { c, v in c.breakMins = v }
            menuRow("Summary", "bell", cfg.summaryHour, sum,
                    detail: cfg.summaryHour > 0 ? "Alert at " + (sum.first { $0.1 == cfg.summaryHour }?.0 ?? "\(cfg.summaryHour):00") + " with today's total" : "Off: no summary alert",
                    help: "Daily summary: a notification with today's total and top apps") { c, v in c.summaryHour = v }
            if model.notificationsOff { notificationsRow }

            Spacer(minLength: 16)
            Button { model.exportCSV() } label: {
                Label("Export CSV", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
            }
            .glassButton()
            .controlSize(.large)
            .help("Saves your full history to the Desktop as screen_time_history.csv")
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// When the figures were last read. Turns into a warning, with words, once reading fails.
    @ViewBuilder var freshness: some View {
        let t = model.lastRead.map { DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short) }
        if let t, model.issue?.stale != true {
            Text("Updated " + t).font(.system(size: 11)).foregroundColor(subtle)
        } else {
            Label(t.map { "Not updated since " + $0 } ?? "Not updated yet", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11)).foregroundColor(Color(nsColor: orangeInk)).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Break reminders and the summary are silent while macOS blocks notifications: say so where they are set, with the fix.
    var notificationsRow: some View {
        Button { model.fix(.notifications) } label: {
            row {
                icon("bell.slash", on: true, tint: Color(nsColor: orange))
                VStack(alignment: .leading, spacing: 0) {
                    Text("Notifications are off").font(.system(size: 13))
                    Text("Open Settings to allow them").font(.system(size: 10)).foregroundColor(subtle)
                }
            }
        }
        .buttonStyle(.plain)
        .help("Break reminders and the daily summary need notifications. Opens System Settings → Notifications.")
    }

    func header(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundColor(subtle).padding(.horizontal, 8).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    func icon(_ symbol: String, on: Bool, tint: Color = accent) -> some View {
        Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundColor(on ? .white : tint)
            .frame(width: 24, height: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? tint : tint.opacity(0.13)))
    }

    func row<C: View>(selected: Bool = false, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 10) { c() }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Color.primary.opacity(0.09) : .clear))
            .contentShape(Rectangle())
    }

    func nav(_ p: DashPage, badge: Int = 0) -> some View {
        let on = page == p, n = DashPage.views.firstIndex(of: p).map { $0 + 1 }  // ⌘1–⌘4 come from the View menu
        return Button { page = p } label: {
            row(selected: on) {
                icon(p.symbol, on: on)
                Text(p.title).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 4)
                if badge > 0 {
                    Text("\(badge)").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundColor(subtle)
                        .padding(.horizontal, 7).padding(.vertical, 1).background(Capsule().fill(Color.primary.opacity(0.07)))
                }
            }
        }
        .buttonStyle(.plain)
        .help(n.map { "\(p.title) (⌘\($0))" } ?? p.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    func pauseRow(_ since: Date?) -> some View {
        Button { model.setPaused(since == nil) } label: {
            row {
                icon(since == nil ? "pause.fill" : "play.fill", on: since != nil, tint: since == nil ? accent : Color(nsColor: orange))
                VStack(alignment: .leading, spacing: 0) {
                    Text(since == nil ? "Pause tracking" : "Resume tracking").font(.system(size: 13))
                    Text(since.map { "Paused since " + DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short) } ?? "Until you resume or midnight")
                        .font(.system(size: 10)).foregroundColor(subtle)
                }
            }
        }
        .buttonStyle(.plain)
    }

    func menuRow(_ label: String, _ symbol: String, _ cur: Int, _ opts: [(String, Int)], detail: String? = nil, help: String,
                 _ set: @escaping (inout Config, Int) -> Void) -> some View {
        row {
            icon(symbol, on: false)
            VStack(alignment: .leading, spacing: 1) {  // the detail runs under label and picker, so it has the width to say the whole condition
                HStack(spacing: 4) {
                    Text(label).font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 4)
                    Picker(label, selection: Binding(get: { cur }, set: { v in model.setConfig { set(&$0, v) } })) {
                        ForEach(opts, id: \.1) { Text($0.0).tag($0.1) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize().controlSize(.small)
                }
                if let d = detail { Text(d).font(.system(size: 10)).foregroundColor(subtle).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .help(help)
    }
}

struct DashboardView: View {
    @ObservedObject var model: DashModel
    private var page: DashPage {  // kept in the model, so the View menu can switch pages
        get { model.page }
        nonmutating set { model.page = newValue }
    }
    @State private var range = DashRange.d7  // view state, so the 60 s refresh never resets what the user picked
    @State private var daySort = [KeyPathComparator(\DashRow.date, order: .reverse)]
    @State private var hourSort = [KeyPathComparator(\HourRow.id)]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = model.store, x = dashData(s, range, now: model.now)
        HStack(spacing: 0) {
            if !model.sidebarHidden {
                Sidebar(model: model, page: $model.page)
                    .frame(width: 240)
                    .padding(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 0))
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            GeometryReader { g in detail(s, x, width: g.size.width) }
        }
        .overlay(alignment: .topLeading) { sidebarToggle }  // outside the sidebar, so it stays in one place whether the sidebar shows or not
        .ignoresSafeArea()
        .background(Backdrop())
        .frame(minWidth: 780, minHeight: 560)
    }

    /// Hides and shows the sidebar. Sits beside the window controls, vertically centred on them, as in Finder and Mail.
    var sidebarToggle: some View {
        let c = model.windowControls, hidden = model.sidebarHidden
        return Button { model.toggleSidebar() } label: {
            Image(systemName: "sidebar.left").font(.system(size: 14, weight: .medium)).frame(width: toggleSize, height: toggleSize).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundColor(.secondary)
        .help(hidden ? "Show the sidebar (⌃⌘S)" : "Hide the sidebar (⌃⌘S)")
        .accessibilityLabel(hidden ? "Show sidebar" : "Hide sidebar")
        .padding(.leading, c.maxX + toggleGap).padding(.top, c.midY - toggleSize / 2)
    }
    let toggleSize: CGFloat = 28, toggleGap: CGFloat = 10

    // MARK: detail column

    @ViewBuilder func detail(_ s: Store, _ x: DashData, width: CGFloat) -> some View {
        let wide = width >= 760, twoRow = page.ranged && width < 700, top: CGFloat = twoRow ? 150 : 104
        ZStack(alignment: .top) {
            if page == .history {
                VStack(spacing: 16) { banner; history(x) }.padding(EdgeInsets(top: top, leading: 20, bottom: 16, trailing: 20))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { banner; pageBody(s, x, wide: wide) }  // what needs fixing comes first
                        .padding(EdgeInsets(top: top, leading: 20, bottom: 32, trailing: 20))
                        .frame(maxWidth: 1080)
                        .frame(maxWidth: .infinity)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: range)
                }
            }
            ZStack { Rectangle().fill(.ultraThinMaterial); Color(nsColor: pageColor).opacity(0.55) }  // scroll edge: content softens as it slides under the header
                .mask(LinearGradient(colors: [.black, .black, .black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))
                .frame(height: top - 8)
                .allowsHitTesting(false)
            // With the sidebar hidden the header starts past the window controls and the sidebar toggle; the 1080 frame centres it on wide windows,
            // so only the part of the indent that centring leaves uncovered is added.
            let clear = model.windowControls.maxX + toggleGap + toggleSize + 12 - max(0, (width - 1080) / 2)
            pageHeader(x, twoRow: twoRow)
                .padding(.top, 34)  // inside the toolbar's tall title bar: clicks still reach the header's controls, and its empty glass drags the window
                .padding(.leading, model.sidebarHidden ? max(20, clear) : 20).padding(.trailing, 20)
                .frame(maxWidth: 1080)
        }
    }

    @ViewBuilder func pageHeader(_ x: DashData, twoRow: Bool) -> some View {
        let title = VStack(alignment: .leading, spacing: 0) {
            Text(page.title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(subtitle(x)).font(.system(size: 11)).foregroundColor(subtle).lineLimit(1)
        }
        let picker = Picker("Range", selection: $range) { ForEach(DashRange.allCases) { Text($0.rawValue).tag($0) } }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        Group {
            if !page.ranged {
                HStack { title; Spacer(minLength: 0) }
            } else if twoRow {
                VStack(alignment: .leading, spacing: 10) { title; picker }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 16) { title; Spacer(minLength: 16); picker }
            }
        }
        .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 8)
        .frame(minHeight: 52)
        .glass(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    func subtitle(_ x: DashData) -> String {
        switch page {
        case .overview: return DateFormatter.localizedString(from: model.now, dateStyle: .full, timeStyle: .none)
        case .apps, .activity: return x.scopeName.prefix(1).uppercased() + x.scopeName.dropFirst()
        case .history: return x.month ? "Totals by month · click a column to sort" : "Day by day, \(x.scopeName) · click a column to sort"
        case .leave: return "Left out of every figure; the usage is still recorded"
        case .focus: return "Tag the apps you use, from the last 30 days"
        }
    }

    @ViewBuilder var banner: some View {
        if let i = model.issue { IssueBanner(issue: i) { model.fix(i.fix) } }
    }

    /// Fresh install: nothing recorded yet. When reading is blocked the banner above holds the fix, so this only says what will appear.
    func noData() -> some View {
        let blocked = model.issue?.stale == true
        return emptyState("hourglass", "No workday recorded yet",
                          blocked ? "Your hours, apps and history appear here once \(brandName) can read Screen Time."
                                  : "Your hours, apps and history appear here within a minute of \(brandName) reading Screen Time.",
                          action: blocked ? nil : ("Refresh now", model.refresh))
    }

    /// A range with totals but no per-app or per-hour detail: say which range, why, and offer the widest one.
    func noDetail(_ x: DashData, _ symbol: String, _ what: String) -> some View {
        emptyState(symbol, range.days != nil ? "No \(what) in the \(x.scopeName)" : "No \(what) yet",
                   "\(brandName) keeps per-app and per-hour time from the day it first ran. Days before that only have a total.",
                   action: range.days != nil ? ("Show all days", { range = .all }) : nil)
    }

    @ViewBuilder func pageBody(_ s: Store, _ x: DashData, wide: Bool) -> some View {
        if x.all.isEmpty && page != .leave {
            noData().padding(24).panel()
        } else {
            switch page {
            case .overview: overview(s, x, wide: wide)
            case .apps: apps(s, x)
            case .activity: activity(x)
            case .leave: leave(s)
            case .focus: focus(s)
            case .history: EmptyView()
            }
        }
    }

    func card<C: View>(_ title: String, _ sub: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(sub).font(.system(size: 12)).foregroundColor(subtle)
            }
            c()
        }
        .padding(EdgeInsets(top: 20, leading: 24, bottom: 20, trailing: 24))
        .panel()
    }

    // MARK: pages

    func overview(_ s: Store, _ x: DashData, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            hero(s, x, wide: wide)
            rangeHeading(x)
            tiles(s, x, cols: wide ? 3 : 2)
            card(x.month ? "Hours per month" : "Hours per day", x.scopeName) {
                ColumnChart(bars: x.rows.map { r in
                    ChartBar(id: r.id, label: r.label, long: r.long, secs: r.secs, extra: x.month ? "\(r.active) active weekdays · \(hm(r.avg)) avg" : nil, leave: r.leave)
                }, unit: 3600, suffix: "h", fmt: hm, goal: x.month ? 0 : Double(s.config.goalHours), goalLabel: "\(s.config.goalHours)h goal", labelLast: true, month: x.month)
                HStack(alignment: .center, spacing: 12) {  // the chart in words, and the same numbers as a table
                    hint(chartSummary(s, x))
                    Spacer(minLength: 12)
                    Button { page = .history } label: { Label("Show as table", systemImage: "tablecells") }.glassButton().help("Open History (⌘4)")
                }
            }
            hint("Foreground app time, as macOS Screen Time reports it. History starts \(x.all[0].k). macOS only keeps about 4 weeks of Screen Time data, so older days and full months build up while the app keeps running. Totals can trail real time by a few minutes.")
                .padding(.horizontal, 8)
        }
    }

    /// Names the period the tiles and chart cover, and what the change chips compare against, once and above them.
    func rangeHeading(_ x: DashData) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(x.scopeName.prefix(1).uppercased() + x.scopeName.dropFirst()).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if let n = range.days, !x.chips.isEmpty {
                hint("Changes compare the last \(n) full days with the \(n) days before them. Today counts once it ends.")
            }
        }
        .padding(.horizontal, 8).padding(.top, 8)
    }

    func chartSummary(_ s: Store, _ x: DashData) -> String {
        guard let peak = x.rows.filter({ !$0.leave }).max(by: { $0.secs < $1.secs }), peak.secs > 0 else { return "No time recorded in this range." }
        if x.month { return "Highest month: \(peak.long), \(hm(peak.secs)). \(x.rows.count) month\(x.rows.count == 1 ? "" : "s") recorded." }
        return "Highest day: \(peak.long), \(hm(peak.secs)). \(x.hit) of \(x.weekdays) weekdays reached the \(s.config.goalHours)h goal."
    }

    @ViewBuilder func apps(_ s: Store, _ x: DashData) -> some View {
        let f = x.fig, other = max(0, f.appSecs - f.focus - f.distraction)
        if f.apps.isEmpty {
            card("Where the time went", x.scopeName) { noDetail(x, "square.stack.3d.up", "app data") }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                card("Focus balance", x.scopeName) {
                    if f.focus + f.distraction > 0 {
                        GeometryReader { g in
                            HStack(spacing: 3) {
                                ForEach([(f.focus, accent), (f.distraction, Color(nsColor: orange)), (other, Color.secondary.opacity(0.45))].filter { $0.0 > 0 }, id: \.0) { part in
                                    Capsule().fill(part.1).frame(width: max(6, (g.size.width - 6) * CGFloat(part.0 / f.appSecs)))
                                }
                            }
                        }
                        .frame(height: 14)
                        .accessibilityHidden(true)  // the figures below carry the same split in words
                        HStack(spacing: 24) {
                            balance("focus", f.focus, f.appSecs)
                            balance("distraction", f.distraction, f.appSecs)
                            balance("neutral", other, f.appSecs)
                        }
                    } else {
                        hint("Tag apps as Focus or Distraction to see how your time splits.")
                    }
                    Button { page = .focus } label: { Label("Edit categories", systemImage: "tag") }.glassButton()
                }
                card("Where the time went", x.scopeName) { AppsPanel(f: f, cfg: s.config, names: s.names, icon: model.icon) }
            }
        }
    }

    func balance(_ cat: String, _ v: Double, _ of: Double) -> some View {
        let c = cat == "focus" ? accent : cat == "distraction" ? Color(nsColor: orange) : Color.secondary.opacity(0.6)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(c).frame(width: 8, height: 8)
            Text(catName(cat)).font(.system(size: 12)).foregroundColor(subtle)
            Text("\(Int((v / max(1, of) * 100).rounded()))%").font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
            Text(hm(v)).font(.system(size: 11).monospacedDigit()).foregroundColor(subtle)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder func activity(_ x: DashData) -> some View {
        let f = x.fig
        if f.withDetail == 0 {
            card("When you work", "average minutes per hour") { noDetail(x, "clock", "hourly data") }
        } else {
            let pk = f.hours.firstIndex(of: f.hours.max() ?? 0) ?? 0
            VStack(alignment: .leading, spacing: 16) {
                card("When you work", "average minutes per hour") {
                    ColumnChart(bars: (0..<24).map { h in
                        ChartBar(id: "\(h)", label: hour12(h), long: "\(h):00 to \(h + 1):00", secs: f.hours[h], extra: "average over \(f.withDetail) days", leave: false)
                    }, unit: 60, suffix: "m", fmt: { "\(Int(($0 / 60).rounded()))m" }, every: 3)
                    hint("Busiest hour: \(pk):00 to \(pk + 1):00. \(f.withDetail) of \(x.scope.count) days with app data.")
                }
                card("By hour", "click a column to sort") {
                    Table(f.hours.enumerated().map { HourRow(id: $0.offset, long: "\($0.offset):00 to \($0.offset + 1):00", mins: $0.element / 60) }.sorted(using: hourSort), sortOrder: $hourSort) {
                        TableColumn("Hour", value: \HourRow.id) { Text($0.long) }
                        TableColumn("Avg minutes", value: \HourRow.mins) { Text(String(format: "%.1f", $0.mins)).monospacedDigit() }
                    }
                    .clearTableBackground()
                    .frame(height: 420)
                }
            }
        }
    }

    @ViewBuilder func history(_ x: DashData) -> some View {
        Group {
            if x.all.isEmpty {
                noData().padding(12)
            } else if x.month {  // a sortable native table: sticky header, click a column to sort
                Table(x.rows.sorted(using: daySort), sortOrder: $daySort) {
                    TableColumn("Month", value: \DashRow.date) { Text($0.long) }
                    TableColumn("Hours", value: \DashRow.hours) { Text(String(format: "%.2f", $0.hours)).monospacedDigit() }
                    TableColumn("h:mm", value: \DashRow.secs) { Text(hm($0.secs)).monospacedDigit() }
                    TableColumn("Active weekdays", value: \DashRow.active) { Text("\($0.active)").monospacedDigit() }
                    TableColumn("Avg per active weekday", value: \DashRow.avg) { Text(hm($0.avg)).monospacedDigit() }
                }
                .clearTableBackground()
            } else {
                Table(x.rows.sorted(using: daySort), sortOrder: $daySort) {
                    TableColumn("Day", value: \DashRow.date) { Text($0.long) }
                    TableColumn("Hours", value: \DashRow.hours) { Text(String(format: "%.2f", $0.hours)).monospacedDigit() }
                    TableColumn("h:mm", value: \DashRow.secs) { Text(hm($0.secs)).monospacedDigit() }
                }
                .clearTableBackground()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }

    func leave(_ s: Store) -> some View {
        let fmt = dashFmt("EEEE, d MMMM")
        return card("Days", "a week back to three weeks ahead") {
            VStack(spacing: 0) {
                ForEach(-7...21, id: \.self) { i in
                    let day = cal.date(byAdding: .day, value: i, to: model.now)!, k = keyFmt.string(from: day), on = s.leave.contains(k)
                    HStack(spacing: 10) {
                        Image(systemName: on ? symName("beach.umbrella.fill", "sun.max.fill") : "calendar")
                            .foregroundColor(on ? Color(nsColor: orange) : subtle).frame(width: 20)
                        Text(fmt.string(from: day)).font(.system(size: 13, weight: i == 0 ? .semibold : .regular))
                        if i == 0 {
                            Text("Today").font(.system(size: 10, weight: .semibold)).foregroundColor(Color(nsColor: blueInk))
                                .padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(accent.opacity(0.13)))
                        }
                        if isWeekend(day) { Text("weekend").font(.system(size: 11)).foregroundColor(subtle) }
                        Spacer()
                        Toggle("Leave on \(fmt.string(from: day))", isOn: Binding(get: { on }, set: { _ in model.toggleLeave(k) }))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small).fixedSize()
                    }
                    .padding(.vertical, 7)  // past days stay full strength: dimming the text would drop it below 4.5:1
                    if i < 21 { Rectangle().fill(hairline).frame(height: 1) }
                }
            }
        }
    }

    func focus(_ s: Store) -> some View {
        let recent = figures(Array(dayRecords(s, today: model.now).suffix(30)), cfg: s.config)
        let cat = { (id: String) in s.config.focus.contains(id) ? "focus" : s.config.distraction.contains(id) ? "distraction" : "neutral" }
        return card("Your apps", "most used first") {
            if recent.apps.isEmpty {
                emptyState("scope", "No apps to tag yet", "The apps you use show up here, most used first, once \(brandName) has recorded a day of per-app time.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(recent.apps.prefix(30))) { a in
                        let name = s.names[a.id] ?? a.id.split(separator: ".").last.map(String.init) ?? a.id
                        HStack(spacing: 12) {
                            Group {
                                if let i = model.icon(a.id) { Image(nsImage: i).resizable() } else { Image(systemName: "app.dashed").resizable().foregroundColor(subtle) }
                            }
                            .frame(width: 22, height: 22)
                            .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(name).font(.system(size: 13)).lineLimit(1)
                                Text(hm(a.secs)).font(.system(size: 11).monospacedDigit()).foregroundColor(subtle)
                            }
                            Spacer(minLength: 8)
                            Picker("Category for \(name)", selection: Binding(get: { cat(a.id) }, set: { model.setCategory(a.id, $0) })) {
                                ForEach(["focus", "neutral", "distraction"], id: \.self) { Text(catName($0)).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                        }
                        .padding(.vertical, 7)
                        Rectangle().fill(hairline).frame(height: 1)
                    }
                }
            }
        }
    }

    // MARK: overview parts

    @ViewBuilder func hero(_ s: Store, _ x: DashData, wide: Bool) -> some View {
        let gh = s.config.goalHours, t = x.all[x.all.count - 1]
        let today = toHistory(TodayCard(secs: t.secs, goal: Double(gh * 3600), goalHours: gh, leave: t.off))
        let week = toHistory(WeekCard(secs: x.week, goal: x.weekGoal, goalHours: gh * max(1, 5 - x.weekLeave), leave: x.weekLeave))
        if wide {
            HStack(spacing: 16) { today; week }.fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(spacing: 16) { today; week }
        }
    }

    /// Today and This week open the day-by-day table behind them, like the tiles.
    func toHistory<V: View>(_ card: V) -> some View {
        Button { page = .history } label: { card.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help("Open History (⌘4)")
            .accessibilityHint("Opens History")
    }

    func tiles(_ s: Store, _ x: DashData, cols: Int) -> some View {
        let f = x.fig, nD = f.withDetail, gh = s.config.goalHours, dataHint = "\(nD) of \(x.scope.count) days with app data"
        var list = [
            // opens: each number links to the page with the detail behind it
            TileData(id: "streak", symbol: symName("flame.fill", "calendar"), label: "Goal streak", value: "\(x.streak) day\(x.streak == 1 ? "" : "s")",
                     hint: "\(x.hit) of \(x.weekdays) weekdays at \(gh)h in range", opens: .history),
            TileData(id: "avg", symbol: "speedometer", label: "Average per active weekday", value: hm(f.average),
                     hint: "\(f.avgDays) active weekdays · weekends counted in the total", chip: x.chips["avg"], opens: .history),
            TileData(id: "total", symbol: "sum", label: "Total", value: hm(f.total), hint: x.scopeName, chip: x.chips["total"], opens: .history),
            TileData(id: "block", symbol: "timer", label: "Longest focus block", value: nD > 0 ? hm(Double(f.best)) : "–",
                     hint: nD > 0 ? "\(f.bestDay.map { dayMonth.string(from: $0) } ?? "") · gaps under 5 min" : "needs app data", chip: x.chips["block"], opens: .activity),
            TileData(id: "switch", symbol: "arrow.left.arrow.right", label: "App switches per hour", value: f.switchesPerHour.map { String(format: "%.1f", $0) } ?? "–",
                     hint: nD > 0 ? dataHint : "needs app data", chip: x.chips["switch"], opens: .activity),
        ]
        if let share = f.focusShare {
            list.append(TileData(id: "focus", symbol: "scope", label: "Focus share", value: "\(Int((share * 100).rounded()))%",
                                 hint: "\(Int((f.distraction / f.appSecs * 100).rounded()))% distraction · \(dataHint)", chip: x.chips["focus"], points: true, opens: .apps))
        }
        let rows = stride(from: 0, to: list.count, by: cols).map { Array(list[$0..<min($0 + cols, list.count)]) }
        let help = "Last \(range.days ?? 0) full days vs the \(range.days ?? 0) days before them (today not counted)"
        return VStack(spacing: 16) {
            ForEach(rows.indices, id: \.self) { i in
                HStack(alignment: .top, spacing: 16) { ForEach(rows[i]) { TileView(t: $0, chipHelp: help) { page = $0 } } }
                    .fixedSize(horizontal: false, vertical: true)  // tiles in a row share one height
            }
        }
    }
}

// MARK: - App

final class Act { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f } }

final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)  // strong ref, or it vanishes
    var store = Store()
    var loadError: String?
    var lastError: String?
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

    func notify(_ title: String, _ body: String, category: String = "") {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.categoryIdentifier = category
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func tick() {
        if store.pausedAt != nil || store.leave.contains(keyFmt.string(from: Date())) { block = Block(); return }  // paused or on leave: not working, so no break reminders and a fresh block on resume
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if breakTick(&block, idle: idle, now: Date(), mins: store.config.breakMins), notifOK == true, let st = block.start {
            notify("Time for a break", "You've been going for \(Int(Date().timeIntervalSince(st) / 60)) minutes. Stand up, stretch, look away for 5.", category: "break")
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
            lastRead = Date()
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

    /// What is wrong right now, in words, with its fix. nil when everything works.
    func issue() -> Issue? {
        if loadError != nil {
            return Issue(title: "\(brandName) can't open its history",
                         detail: "\((histPath as NSString).abbreviatingWithTildeInPath) can't be read, so \(brandName) won't save over it and lose your days. Move the file somewhere else and reopen \(brandName) to start a new history.",
                         fix: .showHistory)
        }
        guard let e = lastError else { return nil }
        switch fixFor(e) {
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
            refresh()
            announce(issue().map { $0.title } ?? "Updated")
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
        b.toolTip = lastError.map { "\(brandName): \($0)" } ?? "\(brandName): \(hm(secs)) of \(Int(goal / 3600))h today"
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
            let day = cal.date(byAdding: .day, value: -i, to: now)!, k = keyFmt.string(from: day)
            return DayBar(id: k, letter: wf.string(from: day), secs: Double(min(store.days[k] ?? 0, 86400)), today: i == 0, leave: store.leave.contains(k))
        }
        if !onLeave {
            h.apps = (d?.apps ?? [:]).sorted { $0.value > $1.value }.prefix(4).map { AppRow(id: $0.key, name: name($0.key), icon: icon($0.key), secs: Double($0.value), cat: category($0.key)) }
        }
        let monday = cal.date(byAdding: .day, value: -((cal.component(.weekday, from: now) + 5) % 7), to: sod)!
        let week = (0..<7).map { cal.date(byAdding: .day, value: $0, to: monday)! }.filter { $0 <= now }.map { keyFmt.string(from: $0) }
            .filter { !store.leave.contains($0) }.reduce(0.0) { $0 + Double(store.days[$1] ?? 0) }
        let block = onLeave ? nil : d.flatMap { $0.longest > 0 ? $0 : nil }
        h.stats = [("Longest block", block.map { hm(Double($0.longest)) } ?? "–"), ("App switches", block.map { "\($0.switches)" } ?? "–"), ("This week", hm(week))]
        return h
    }

    func render() {
        let now = Date(), tk = keyFmt.string(from: now), cfg = store.config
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
            let day = cal.date(byAdding: .day, value: i, to: now)!, k = keyFmt.string(from: day)
            return mi(lf.string(from: day) + (i == 0 ? "  (today)" : ""), checked: store.leave.contains(k)) { self.toggleLeave(k) }
        }))
        lines.append(.separator())

        let apps = (d?.apps ?? [:]).sorted(by: { $0.value > $1.value }).prefix(8).map { appItem($0.key, $0.value) }
        lines.append(parent("Focus & distraction apps", image: sym("tag"), apps.isEmpty ? [mi("No app data yet")] : apps))
        lines.append(parent("Last 7 days", image: sym("chart.bar"), (0..<daysBack).map { i in
            let day = cal.date(byAdding: .day, value: -i, to: now)!, dk = keyFmt.string(from: day)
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
        let day = keyFmt.string(from: now), secs = Double(store.days[day] ?? 0), goal = Double(store.config.goalHours * 3600)
        return Snapshot(day: day, secs: secs, goalHours: store.config.goalHours,
                        finish: projectedFinish(secs: secs, goal: goal, span: todaySpan, paused: todayPaused)?.timeIntervalSince1970,
                        pausedAt: store.pausedAt, leave: store.leave.contains(day), problem: widgetProblem(issue()),
                        asOf: lastRead?.timeIntervalSince1970)
    }

    /// Writes widget.json when it changed (even while history.js can't be read: the widget then says so) and reloads the widget when needsReload says to.
    func publishSnapshot(now: Date) {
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
            if lastError?.hasPrefix(exportFailed) == true { lastError = nil; render() }
            NSWorkspace.shared.activateFileViewerSelecting([url])
            announce("Saved \(url.lastPathComponent) to the Desktop")
        } catch {
            lastError = "\(exportFailed): \(error.localizedDescription)"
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

if CommandLine.arguments.contains("--test") {
    selfTest()
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--iconset"), i + 1 < CommandLine.arguments.count {
    do { try writeIconset(CommandLine.arguments[i + 1]) } catch { fatalError("iconset: \(error)") }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)  // no Dock icon
let controller = Controller()
app.delegate = controller
app.run()
