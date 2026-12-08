import AppKit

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
    // switching notifications on in System Settings must reach the app: every allowed status counts, undecided stays nil
    check(notificationsAllowed(.authorized) == true && notificationsAllowed(.provisional) == true, "allowed notifications")
    check(notificationsAllowed(.denied) == false && notificationsAllowed(.notDetermined) == nil, "denied / undecided notifications")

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
    for (d, h) in [(1, 9.0), (2, 9), (4, 1), (5, 9), (6, 9), (7, 2)] { w.days[dayKey(t(d, 12))] = Int(h * 3600) }
    w.leave = [dayKey(t(5, 12))]
    w.detail[dayKey(t(5, 12))] = Detail(apps: ["A": 9 * 3600], longest: 9000)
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
    check(fixFor(.read(.noAccess)) == .fullDiskAccess && fixFor(.history("x")) == .showHistory && fixFor(.export("Operation not permitted")) == .export
          && fixFor(.read(.sqlite(status: 1, message: "database is locked"))) == .retry
          && fixFor(.read(.sqlite(status: 1, message: "Error: unable to open database file"))) == .retry
          && fixFor(.read(.launch("x"))) == .retry && fixFor(.save("x")) == .retry, "each error kind picks its fix, whatever the message says")
    let probe = NSTemporaryDirectory() + "daymark-probe-\(getpid())"
    FileManager.default.createFile(atPath: probe, contents: Data("x".utf8))
    check(accessFailure(probe) == nil, "a readable file is not an access failure")
    chmod(probe, 0)
    check(accessFailure(probe) == .noAccess, "an unreadable file is an access failure")
    try? FileManager.default.removeItem(atPath: probe)
    check(AppError.read(.sqlite(status: 1, message: "")).message == "sqlite3 exited with status 1", "an empty sqlite message still says something")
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
    let rows = [row(t(1, 22), t(1, 23), "Y"), row(t(2, 9), t(2, 11), "A"), row(t(2, 13), t(2, 14), "B")]
    let sum = summarize(rows, pauses: [(t(2, 10), t(2, 10, 30)), (t(2, 11, 30), t(2, 12))], now: t(2, 15))
    check(sum.totals == aggregate(cut(segments(rows), [(t(2, 10), t(2, 10, 30)), (t(2, 11, 30), t(2, 12))])).totals, "summarize matches the pipeline")
    check(sum.totals["2026-10-02"] == 2.5 * 3600, "the paused half hour is cut")
    check(sum.todaySpan.map { $0.0 == t(2, 9) && $0.1 == t(2, 14) } == true, "today's span is first start to last end, yesterday left out")
    check(sum.todayPaused == 3600, "both pauses inside today's span count")
    check(summarize([], pauses: [], now: t(2, 15)).todaySpan == nil, "no rows, no span")
    let savedZone = NSTimeZone.default
    NSTimeZone.default = TimeZone(identifier: "UTC")!
    let late = Date(timeIntervalSince1970: 1_790_897_400)  // 2026-10-01 23:30 UTC
    check(dayKey(late) == "2026-10-01", "UTC day key")
    NSTimeZone.default = TimeZone(identifier: "Asia/Karachi")!  // UTC+5
    check(dayKey(late) == "2026-10-02" && cal.component(.hour, from: late) == 4, "day key and hour follow the zone in effect now")
    let tz = aggregate([Seg(start: late, end: late.addingTimeInterval(3600), app: "A")])
    check(tz.totals.keys.sorted() == ["2026-10-02"] && tz.detail["2026-10-02"]!.hours[4] == 1800 && tz.detail["2026-10-02"]!.hours[5] == 1800, "aggregate buckets in the current zone")
    check(dayDate("2026-10-02").map { dayKey($0) } == "2026-10-02" && dayDate("2026-13-40") == nil && dayDate("x") == nil, "dayDate round-trips and rejects bad keys")
    check(cal.identifier == .gregorian, "day keys use the Gregorian calendar whatever the user's calendar is")
    NSTimeZone.default = savedZone
    print("ok")
}
