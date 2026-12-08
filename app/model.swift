import Foundation

let brandName = "Daymark"
let daysBack = 7
let refreshSecs: TimeInterval = 60
let tickSecs: TimeInterval = 30
let idleGap: TimeInterval = 300  // 5 min without input or app usage = a break, ends a focus block
let db = NSHomeDirectory() + "/Library/Application Support/Knowledge/knowledgeC.db"
// never write inside the signed .app. Set on first use: moves the folder from the app's first name if only that one exists
let dataDir = resolveDataDir()
let histPath = dataDir + "/history.js"  // our only store. JSON behind a JS prefix (from when an HTML page read it); kept so existing files still load
let prefix = "window.HISTORY = "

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

/// Moves "Screen Time Bar" to "Daymark" once, keeping the history. If the move fails it keeps using the old folder, because
/// starting from an empty new one would hide months of history that macOS can no longer re-read.
func resolveDataDir() -> String {
    let base = NSHomeDirectory() + "/Library/Application Support/"
    let new = base + dataFolder, old = base + legacyDataFolder, fm = FileManager.default
    guard !fm.fileExists(atPath: new), fm.fileExists(atPath: old) else { return new }
    do {
        try fm.moveItem(atPath: old, toPath: new)
        return new
    } catch {
        NSLog("\(brandName): couldn't move \(old) to \(new), still using the old folder: \(error.localizedDescription)")
        return old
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
