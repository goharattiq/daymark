// The widget snapshot: the file the app writes and the widget reads, and every decision about what the widget shows.
// Foundation only, so the same file compiles into the app (and its --test self-check) and into the widget.
import Foundation

let widgetKind = "DaymarkToday"
let snapshotFile = "widget.json"
/// The data folder under ~/Library/Application Support, shared by the app and the widget. build.sh grants the widget's sandbox
/// read access to this same path, so change both together. Up to version 1.2 it was "Screen Time Bar"; the app moves it on launch.
let dataFolder = "Daymark"
let legacyDataFolder = "Screen Time Bar"

/// A Gregorian calendar in the zone in effect now. It is always Gregorian, whatever calendar the user picked in System
/// Settings (Buddhist, Japanese, Islamic ...): the keys stored in history.js are Gregorian "yyyy-MM-dd", and a user calendar
/// would write 2569-11-24 or 0008-11-24 instead. The zone comes from `Calendar.current`, which follows the system zone (the
/// app calls `NSTimeZone.resetSystemTimeZone()` when it changes). Each access returns a fresh value type, so there is no
/// shared formatter and it is safe to use from any thread.
var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = Calendar.current.timeZone; return c }

/// "yyyy-MM-dd" for the day `d` falls on in the current zone. Pass `c` to use one calendar value across several calls.
func dayKey(_ d: Date, _ c: Calendar = cal) -> String {
    let p = c.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
}

/// The start of day `k` ("yyyy-MM-dd") in the current zone, or nil when `k` isn't such a day.
/// `Calendar.date(from:)` rolls month 13 over into the next year, so the result must map back to `k`.
func dayDate(_ k: String, _ c: Calendar = cal) -> Date? {
    let p = k.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
    guard p.count == 3, let y = p[0], let m = p[1], let d = p[2] else { return nil }
    guard let date = c.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
    return dayKey(date, c) == k ? c.startOfDay(for: date) : nil
}

func hm(_ secs: Double) -> String {
    let m = Int(secs) / 60
    return "\(m / 60)h " + String(format: "%02dm", m % 60)
}

struct Snapshot: Codable, Equatable {
    var day: String        // "yyyy-MM-dd" (dayKey) the figures belong to
    var secs: Double       // today's counted seconds
    var goalHours: Int
    var finish: Double?    // projected finish, epoch seconds; nil = no estimate yet
    var pausedAt: Double?  // epoch seconds, set while paused
    var leave: Bool
    var problem: String?   // why Daymark can't update, in the menu's words
    var asOf: Double?      // last successful Screen Time read, epoch seconds
}

struct Face: Equatable {
    var hours: String   // "5h 07m"; "Leave" on a leave day; "0h 00m" when stale
    var goal: String    // "of 8h"; "" on leave or with no snapshot
    var frac: Double?   // secs / goal, may exceed 1; nil = no ring (leave)
    var done: Bool      // goal reached: green ring
    var reached: Bool   // the line shown is the goal-reached line: green, semibold
    var line: String    // the status line
    var asOf: String?   // "as of 2:31 PM"; nil when stale or never read
    var spoken: String  // VoiceOver label
}

func decodeSnapshot(_ data: Data) -> Snapshot? { try? JSONDecoder().decode(Snapshot.self, from: data) }

private let staleLine = "Daymark hasn't updated today"

func face(_ s: Snapshot?, now: Date, time: (Date) -> String) -> Face {
    func at(_ epoch: Double) -> String { time(Date(timeIntervalSince1970: epoch)) }
    func spoken(_ f: Face, hours: Double, goalHours: Int?) -> String {
        let m = Int(hours) / 60
        var parts: [String] = []
        if f.hours != "Leave" { parts.append("\(m / 60) hours \(m % 60) minutes" + (goalHours.map { " of \($0) hours" } ?? "")) }
        parts.append(f.line.replacingOccurrences(of: " ✓", with: ""))  // VoiceOver would read the tick as "check mark"
        if let a = f.asOf { parts.append("As of " + a.dropFirst("as of ".count)) }
        return parts.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.joined(separator: ". ") + "."
    }
    func make(_ f: Face, hours: Double, goalHours: Int?) -> Face { var f = f; f.spoken = spoken(f, hours: hours, goalHours: goalHours); return f }

    guard let s = s else { return make(Face(hours: "0h 00m", goal: "", frac: 0, done: false, reached: false, line: staleLine, asOf: nil, spoken: ""), hours: 0, goalHours: nil) }
    let goal = Double(s.goalHours) * 3600, today = s.day == dayKey(now)
    // a read from an earlier day (Screen Time unreadable since before midnight) would sit beside today's date as if it were today's
    let asOf = today ? s.asOf.flatMap { dayKey(Date(timeIntervalSince1970: $0)) == dayKey(now) ? "as of " + at($0) : nil } : nil
    // the figures: today's, or none once the day has rolled over (yesterday's hours are never shown as today's)
    var f: Face
    if !today { f = Face(hours: "0h 00m", goal: "of \(s.goalHours)h", frac: 0, done: false, reached: false, line: staleLine, asOf: nil, spoken: "") }
    else if s.leave { f = Face(hours: "Leave", goal: "", frac: nil, done: false, reached: false, line: "", asOf: asOf, spoken: "") }
    else { f = Face(hours: hm(s.secs), goal: "of \(s.goalHours)h", frac: goal > 0 ? s.secs / goal : 0, done: s.secs >= goal, reached: false, line: "", asOf: asOf, spoken: "") }
    let shown = today && !s.leave ? s.secs : 0

    if let p = s.problem { f.line = p }
    else if !today { f.line = staleLine }
    else if s.leave { f.line = "Leave day, not counted" }
    else if let p = s.pausedAt { f.line = "Paused since " + at(p) }
    else if f.done { f.line = "Goal reached ✓"; f.reached = true }
    else if let fin = s.finish {
        f.line = dayKey(Date(timeIntervalSince1970: fin)) == s.day ? "Goal around " + at(fin) : "Not on pace for \(s.goalHours)h today"
    } else { f.line = "Estimate after 30 min" }
    return make(f, hours: shown, goalHours: s.goalHours)
}

/// Only state changes (day, goal, pause, leave, problem, goal reached) reload the widget at once. Figures (secs, finish, asOf) change every
/// minute, so they ride the widget's own 15-minute refresh and stay within WidgetKit's daily reload budget.
func needsReload(_ old: Snapshot?, _ new: Snapshot) -> Bool {
    guard let old = old else { return true }
    return old.day != new.day || old.goalHours != new.goalHours || old.pausedAt != new.pausedAt || old.leave != new.leave || old.problem != new.problem
        || (old.secs >= Double(old.goalHours) * 3600) != (new.secs >= Double(new.goalHours) * 3600)
}
