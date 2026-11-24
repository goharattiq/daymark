import Foundation

// MARK: - Dashboard figures (pure, so the self-check covers them)

/// Calendar weekday is 1 = Sunday … 7 = Saturday.
func isWeekend(_ d: Date) -> Bool { [1, 7].contains(cal.component(.weekday, from: d)) }

struct DayRec { let k: String, d: Date, off: Bool, secs: Double, det: Detail? }

/// Every calendar day from the first record to today. Gaps are 0; leave days are kept (marked) but carry no time and no detail.
func dayRecords(_ s: Store, today: Date) -> [DayRec] {
    guard let first = s.days.keys.min(), var d = dayDate(first) else { return [] }
    let end = cal.startOfDay(for: today), leave = Set(s.leave)
    var out: [DayRec] = []
    while d <= end {
        let k = dayKey(d), off = leave.contains(k)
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
func dashFmt(_ f: String) -> DateFormatter { let d = DateFormatter(); d.dateFormat = f; d.timeZone = TimeZone.autoupdatingCurrent; return d }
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
    o.weekLeave = Set(s.leave).compactMap { dayDate($0) }.filter { $0 >= monday && $0 < saturday }.count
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
