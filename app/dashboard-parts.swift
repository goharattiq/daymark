import AppKit
import SwiftUI

// MARK: - Dashboard window (SwiftUI, live: the controller pushes every refresh into DashModel)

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
