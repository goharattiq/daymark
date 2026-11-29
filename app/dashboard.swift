import AppKit
import SwiftUI

/// Floating glass sidebar: the dashboard's pages, then the same controls as the menu bar menu.
struct Sidebar: View {
    @ObservedObject var model: DashModel
    @Binding var page: DashPage

    var body: some View {
        let s = model.store, cfg = s.config, today = dayKey(model.now)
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
                    let day = cal.date(byAdding: .day, value: i, to: model.now)!, k = dayKey(day), on = s.leave.contains(k)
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
