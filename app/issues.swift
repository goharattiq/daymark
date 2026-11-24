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
let exportFailed = "CSV export failed"
/// sqlite3 reports a TCC denial as "unable to open database" / "authorization denied".
func needsFullDiskAccess(_ e: String) -> Bool { ["unable to open", "authoriz", "not permitted", "Full Disk Access"].contains { e.contains($0) } }
/// Which fix an error message needs. Export first: a failed CSV write can also say "not permitted", but the Screen Time read is fine.
func fixFor(_ e: String) -> Fix { e.hasPrefix(exportFailed) ? .export : needsFullDiskAccess(e) ? .fullDiskAccess : .retry }
/// What the widget says is wrong: the issue's title while the figures are stale. A failed export leaves them current, so it stays off.
func widgetProblem(_ i: Issue?) -> String? { i.flatMap { $0.stale ? $0.title : nil } }
/// One full stop at the end, whether or not the system message brought its own.
func sentence(_ s: String) -> String { s.hasSuffix(".") ? s : s + "." }
