import Foundation

// MARK: - Data pipeline

struct Seg { var start: Date, end: Date, app: String }

/// Why reading Screen Time failed, by kind. Callers pick the fix from the case, never from sqlite3's wording.
enum ReadFailure: Error, Equatable {
    case noAccess, sqlite(status: Int32, message: String), launch(String)
}

/// `.noAccess` when macOS refuses to let this process open `path` (a Full Disk Access denial is EPERM, or EACCES for permissions).
func accessFailure(_ path: String) -> ReadFailure? {
    let fd = open(path, O_RDONLY)
    if fd >= 0 { close(fd); return nil }
    return errno == EPERM || errno == EACCES ? .noAccess : nil
}

func readRows(days: Int) throws -> [Seg] {
    if let f = accessFailure(db) { throw f }
    // Date's reference date is the Mac 2001 epoch, same as ZSTARTDATE
    let cutoff = Int(Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSinceReferenceDate)
    let q = "SELECT ZSTARTDATE, ZENDDATE, ZVALUESTRING FROM ZOBJECT WHERE ZSTREAMNAME = '/app/usage' AND ZSTARTDATE >= \(cutoff) ORDER BY ZSTARTDATE;"
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")  // absolute: Finder-launched apps get a bare PATH
    p.arguments = ["-readonly", db, q]
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch { throw ReadFailure.launch(error.localizedDescription) }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    guard p.terminationStatus == 0 else {
        throw ReadFailure.sqlite(status: p.terminationStatus, message: errText.trimmingCharacters(in: .whitespacesAndNewlines))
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
    let c = cal  // one calendar value for the whole call, so a zone reset midway cannot mix two zones
    var totals: [String: Double] = [:], apps: [String: [String: Double]] = [:], hours: [String: [Double]] = [:]
    for s in segs {
        var cur = s.start
        while cur < s.end {
            let next = min(s.end, c.dateInterval(of: .hour, for: cur)!.end)
            let d = dayKey(cur, c), secs = next.timeIntervalSince(cur)
            totals[d, default: 0] += secs
            apps[d, default: [:]][s.app, default: 0] += secs
            hours[d, default: [Double](repeating: 0, count: 24)][c.component(.hour, from: cur)] += secs
            cur = next
        }
    }
    var longest: [String: Int] = [:], switches: [String: Int] = [:]
    var blockStart: Date?, lastEnd: Date?, lastApp = ""
    func close() {
        if let bs = blockStart, let le = lastEnd {
            let d = dayKey(bs, c)  // a block that crosses midnight counts for the day it started
            longest[d] = max(longest[d] ?? 0, Int(le.timeIntervalSince(bs)))
        }
    }
    for s in segs {
        if let le = lastEnd, s.start.timeIntervalSince(le) < idleGap {
            if s.app != lastApp { switches[dayKey(blockStart!, c), default: 0] += 1 }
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

/// One read's figures, computed off the main thread from the pause list captured when the read started.
struct ReadResult { var totals: [String: Double]; var detail: [String: Detail]; var todaySpan: (Date, Date)?; var todayPaused: TimeInterval }

/// Pauses are cut before aggregating. todaySpan runs from today's first start to its last end.
func summarize(_ rows: [Seg], pauses: [(Date, Date)], now: Date) -> ReadResult {
    let segs = cut(segments(rows), pauses)
    let (totals, detail) = aggregate(segs)
    let c = cal, tk = dayKey(now, c), today = segs.filter { dayKey($0.start, c) == tk }
    let span = today.first.map { ($0.start, today.last!.end) }
    return ReadResult(totals: totals, detail: detail, todaySpan: span, todayPaused: span.map { pausedWithin(pauses, $0.0, $0.1) } ?? 0)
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
