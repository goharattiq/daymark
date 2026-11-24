import AppKit
import SwiftUI

// MARK: - Menu header (SwiftUI, display only: every control stays a native menu item)

struct DayBar: Identifiable { let id: String, letter: String, secs: Double, today: Bool, leave: Bool }
struct AppRow: Identifiable { let id: String, name: String, icon: NSImage?, secs: Double, cat: String }

struct Header {
    var date = "", secs = 0.0, goalHours = 8, leave = false
    var lines: [(symbol: String, text: String)] = []
    var week: [DayBar] = [], apps: [AppRow] = []
    var stats: [(label: String, value: String)] = []
    var goal: Double { Double(goalHours * 3600) }
}

/// Bar with a rounded data end and a square baseline.
struct TopRounded: Shape {
    var radius: CGFloat = 3
    func path(in r: CGRect) -> Path {
        let rd = min(radius, r.height, r.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + rd))
        p.addQuadCurve(to: CGPoint(x: r.minX + rd, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - rd, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + rd), control: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

struct Meter: View {
    let frac: Double, color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.2))
                if frac > 0 { Capsule().fill(color).frame(width: max(6, g.size.width * min(1, frac))) }
            }
        }
        .frame(height: 6)
    }
}

struct WeekChart: View {
    let days: [DayBar], goal: Double, goalHours: Int
    let height: CGFloat = 44
    var body: some View {
        let top = max(goal, days.map(\.secs).max() ?? 0) * 1.1, goalY = height * CGFloat(goal / top)
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 6) {
                ZStack(alignment: .bottom) {
                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(days) { d in
                            Group {
                                if d.leave {
                                    Capsule().fill(Color.secondary.opacity(0.35)).frame(height: 3)
                                } else {
                                    TopRounded().fill(Color(nsColor: blue).opacity(d.today ? 1 : 0.4))
                                        .frame(height: d.secs > 0 ? max(2, height * CGFloat(d.secs / top)) : 0)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    Rectangle().fill(Color.primary.opacity(0.5)).frame(height: 1).offset(y: -goalY)
                }
                .frame(height: height)
                Text("\(goalHours)h").font(.system(size: 9)).foregroundColor(subtle).frame(width: 18, alignment: .leading).offset(y: -goalY + 6)
            }
            HStack(spacing: 6) {
                ForEach(days) { d in
                    Text(d.leave ? "–" : d.letter).font(.system(size: 9, weight: d.today ? .bold : .regular))
                        .foregroundColor(d.today ? .primary : subtle).frame(maxWidth: .infinity)
                }
                Color.clear.frame(width: 18, height: 1)
            }
        }
        .accessibilityElement(children: .ignore)  // the bars alone say nothing to VoiceOver: read each day out
        .accessibilityLabel("Last 7 days against the \(goalHours) hour goal")
        .accessibilityValue(days.map { d in
            (keyFmt.date(from: d.id).map { weekdayName.string(from: $0) } ?? d.letter) + " " + (d.leave ? "leave" : hm(d.secs))
        }.joined(separator: ", "))
    }
}
let weekdayName = dashFmt("EEEE")

struct AppList: View {
    let apps: [AppRow]
    var categorised: Bool { apps.contains { $0.cat != "neutral" } }
    func color(_ c: String) -> Color {
        c == "distraction" ? Color(nsColor: orange) : c == "neutral" && categorised ? Color.secondary.opacity(0.55) : Color(nsColor: blue)
    }
    var body: some View {
        let mx = max(1, apps.map(\.secs).max() ?? 1)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(apps) { a in
                HStack(spacing: 8) {
                    Group {
                        if let i = a.icon { Image(nsImage: i).resizable() } else { Image(systemName: "app.dashed").resizable().foregroundColor(subtle) }
                    }
                    .frame(width: 16, height: 16)
                    Text(a.name).font(.system(size: 12)).lineLimit(1).frame(width: 92, alignment: .leading)
                    GeometryReader { g in Capsule().fill(color(a.cat)).frame(width: max(3, g.size.width * CGFloat(a.secs / mx))) }.frame(height: 5)
                    Text(hm(a.secs)).font(.system(size: 11).monospacedDigit()).foregroundColor(subtle).frame(width: 52, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(a.name), \(hm(a.secs))" + (categorised ? ", \(catName(a.cat))" : ""))
            }
            if categorised {  // identity is never colour alone
                HStack(spacing: 12) {
                    ForEach([("Focus", Color(nsColor: blue)), ("Distraction", Color(nsColor: orange)), ("Neutral", Color.secondary.opacity(0.55))], id: \.0) { l in
                        HStack(spacing: 4) { Circle().fill(l.1).frame(width: 6, height: 6); Text(l.0) }
                    }
                }
                .font(.system(size: 10)).foregroundColor(subtle).padding(.leading, 24)
            }
        }
    }
}

struct HeaderView: View {
    let h: Header
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Image(nsImage: appIcon(18, margin: false))
                Text(brandName).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(h.date).font(.system(size: 11)).foregroundColor(subtle)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(h.leave ? "On leave" : hm(h.secs)).font(.system(size: 30, weight: .semibold))
                    if !h.leave {
                        Text("of \(h.goalHours)h").font(.system(size: 13)).foregroundColor(subtle)
                        Spacer()
                        Text("\(Int(h.secs / h.goal * 100))%").font(.system(size: 13, weight: .medium)).foregroundColor(subtle)
                    }
                }
                if !h.leave { Meter(frac: h.secs / h.goal, color: Color(nsColor: h.secs >= h.goal ? good : blue)) }
                ForEach(Array(h.lines.enumerated()), id: \.offset) { _, l in
                    Label { Text(l.text) } icon: { Image(systemName: l.symbol) }.font(.system(size: 12)).foregroundColor(subtle)
                }
            }
            if !h.week.isEmpty { section("Last 7 days") { WeekChart(days: h.week, goal: h.goal, goalHours: h.goalHours) } }
            if !h.apps.isEmpty { section("Top apps today") { AppList(apps: h.apps) } }
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(h.stats.enumerated()), id: \.offset) { i, s in
                    if i > 0 { Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.value).font(.system(size: 13, weight: .semibold))
                        Text(s.label).font(.system(size: 10)).foregroundColor(subtle)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        }
        .padding(EdgeInsets(top: 8, leading: 14, bottom: 6, trailing: 14))
        .frame(width: 300, alignment: .leading)
    }

    func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(subtle).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}
