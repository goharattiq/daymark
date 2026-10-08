import AppKit
import WebKit

let daysBack = 7
let refreshSecs: TimeInterval = 60
let db = NSHomeDirectory() + "/Library/Application Support/Knowledge/knowledgeC.db"
let dataDir = NSHomeDirectory() + "/Library/Application Support/Screen Time Bar"  // never write inside the signed .app
let histPath = dataDir + "/history.js"  // dashboard.html loads this; also our only history store
let prefix = "window.HISTORY = "
let cal = Calendar.current

typealias Interval = (start: Date, end: Date)

struct Failure: LocalizedError { let errorDescription: String? }

let keyFmt: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

func readIntervals(days: Int) throws -> [Interval] {
    // Date's reference date is the Mac 2001 epoch, same as ZSTARTDATE
    let cutoff = Int(Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSinceReferenceDate)
    let q = "SELECT ZSTARTDATE, ZENDDATE FROM ZOBJECT WHERE ZSTREAMNAME = '/app/usage' AND ZSTARTDATE >= \(cutoff) ORDER BY ZSTARTDATE;"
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
        let f = line.split(separator: "|")
        guard f.count >= 2, let s = Double(f[0]), let e = Double(f[1]) else { return nil }
        return (Date(timeIntervalSinceReferenceDate: s), Date(timeIntervalSinceReferenceDate: e))
    }
}

/// Merge overlaps, split across midnight -> ["yyyy-MM-dd": seconds].
func dailyTotals(_ intervals: [Interval]) -> [String: Double] {
    var merged: [Interval] = []
    for i in intervals.filter({ $0.end > $0.start }).sorted(by: { $0.start < $1.start }) {
        if let last = merged.last, i.start <= last.end {
            merged[merged.count - 1].end = max(last.end, i.end)
        } else {
            merged.append(i)
        }
    }
    var totals: [String: Double] = [:]
    for (s, e) in merged {
        var cur = s
        while cur < e {
            let next = min(e, cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: cur)!))
            totals[keyFmt.string(from: cur), default: 0] += next.timeIntervalSince(cur)
            cur = next
        }
    }
    return totals
}

/// macOS keeps ~4 weeks, so persist daily totals ourselves. max() keeps days whose raw rows got purged.
func updateHistory(_ totals: [String: Double]) throws -> [String: Int] {
    var days: [String: Int] = [:]
    if let s = try? String(contentsOfFile: histPath, encoding: .utf8) {
        guard s.hasPrefix(prefix),  // refuse to overwrite a file we can't read: that would erase the history
              let obj = try? JSONSerialization.jsonObject(with: Data(s.dropFirst(prefix.count).utf8)) as? [String: Any],
              let old = obj["days"] as? [String: Int] else { throw Failure(errorDescription: "history.js is unreadable; not overwriting") }
        days = old
    }
    for (k, v) in totals { days[k] = max(days[k] ?? 0, Int(v.rounded())) }
    try FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
    let json = try JSONSerialization.data(withJSONObject: ["updated": ISO8601DateFormatter().string(from: Date()), "days": days], options: .sortedKeys)
    try (prefix + String(decoding: json, as: UTF8.self)).write(toFile: histPath, atomically: true, encoding: .utf8)
    return days
}

func hm(_ secs: Double) -> String {
    let m = Int(secs) / 60
    return "\(m / 60)h" + String(format: "%02dm", m % 60)
}

func selfTest() {
    func check(_ ok: Bool, _ msg: String) { if !ok { fatalError("FAIL: " + msg) } }
    func t(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 10, day: day, hour: h, minute: m))! }
    let got = dailyTotals([(t(1, 9), t(1, 10)), (t(1, 9, 30), t(1, 11)),  // overlap -> 2h
                           (t(1, 23), t(2, 1))])                          // crosses midnight -> 1h + 1h
    check(got["2026-10-01"] == 3 * 3600, "day1 \(got)")
    check(got["2026-10-02"] == 3600, "day2 \(got)")
    check(hm(3 * 3600 + 5 * 60) == "3h05m", "hm")
    print("ok")
}

final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)  // strong ref, or it vanishes
    var days = 3650  // first refresh backfills everything macOS still has; later ones only need the recent week
    var window: NSWindow?
    var web: WKWebView?

    override init() {
        super.init()
        let sub = NSMenu(), main = NSMenu(), top = NSMenuItem()  // minimal main menu so ⌘W / ⌘Q work while the window is up
        sub.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        sub.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        top.submenu = sub
        main.addItem(top)
        NSApp.mainMenu = main
        refresh()
        Timer.scheduledTimer(withTimeInterval: refreshSecs, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func tail() -> [NSMenuItem] {
        [.separator(),
         NSMenuItem(title: "📊 Open dashboard", action: #selector(openDashboard), keyEquivalent: "d"),
         NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")]
    }

    func show(_ lines: [String]) {
        let menu = NSMenu()
        for l in lines { menu.addItem(NSMenuItem(title: l, action: nil, keyEquivalent: "")) }
        for i in tail() { if i.action == #selector(openDashboard) { i.target = self }; menu.addItem(i) }
        item.menu = menu
    }

    func refresh() {  // ponytail: sqlite3 runs on the main thread, ~100ms; move to a queue if it ever lags the menu
        do {
            let hist = try updateHistory(dailyTotals(readIntervals(days: days)))
            days = daysBack
            let today = Date()
            item.button?.title = "🖥 " + hm(Double(hist[keyFmt.string(from: today)] ?? 0))
            let f = DateFormatter()
            f.dateFormat = "EEE MMM dd"
            show((0..<daysBack).map { i in
                let d = cal.date(byAdding: .day, value: -i, to: today)!
                return "\(f.string(from: d))   \(hm(Double(min(hist[keyFmt.string(from: d)] ?? 0, 86400))))"
            })
        } catch {
            item.button?.title = "🖥 ⚠️"
            show(["Error: \(error.localizedDescription)"])
        }
    }

    @objc func openDashboard() {
        refresh()
        guard let src = Bundle.main.url(forResource: "dashboard", withExtension: "html") else { return }
        let dst = URL(fileURLWithPath: dataDir + "/dashboard.html")  // beside history.js so its relative <script src> works
        try? FileManager.default.removeItem(at: dst)
        try? FileManager.default.copyItem(at: src, to: dst)
        if window == nil {
            let w = WKWebView(frame: .zero), win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 760),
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
