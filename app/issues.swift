import Foundation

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

/// What went wrong, by kind. The kind picks the fix; the message is only for showing.
enum AppError: Equatable {
    case history(String), read(ReadFailure), save(String), export(String)
    var message: String {
        switch self {
        case .history(let m), .save(let m): return m
        case .read(.noAccess): return "Full Disk Access is needed to read Screen Time"
        case .read(.sqlite(let s, let m)): return m.isEmpty ? "sqlite3 exited with status \(s)" : m
        case .read(.launch(let m)): return "Couldn't start sqlite3: \(m)"
        case .export(let m): return "CSV export failed: \(m)"
        }
    }
}
func fixFor(_ e: AppError) -> Fix {
    switch e {
    case .history: return .showHistory
    case .read(.noAccess): return .fullDiskAccess
    case .export: return .export
    default: return .retry
    }
}
/// What the widget says is wrong: the issue's title while the figures are stale. A failed export leaves them current, so it stays off.
func widgetProblem(_ i: Issue?) -> String? { i.flatMap { $0.stale ? $0.title : nil } }
/// One full stop at the end, whether or not the system message brought its own.
func sentence(_ s: String) -> String { s.hasSuffix(".") ? s : s + "." }
