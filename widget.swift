// The Daymark desktop widget: reads the snapshot the app writes and draws it. It never counts forward and never writes.
// Compiled with snapshot.swift into DaymarkWidget.appex by build.sh.
import WidgetKit
import SwiftUI

/// The real home folder. Inside the sandbox NSHomeDirectory() is the widget's container, so ask the user database.
func realHome() -> String {
    if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
    return NSHomeDirectory()
}

let menuTime: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "h:mm a"
    return f
}()

func loadSnapshot() -> Snapshot? {
    let path = realHome() + "/Library/Application Support/" + dataFolder + "/" + snapshotFile
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
    return decodeSnapshot(data)
}

struct DayEntry: TimelineEntry {
    let date: Date
    let face: Face
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> DayEntry {
        DayEntry(date: Date(), face: Face(hours: "5h 07m", goal: "of 8h", frac: 5.12 / 8, done: false, reached: false, line: "Goal around 5:40 PM", asOf: nil,
                                          spoken: "5 hours 7 minutes of 8 hours. Goal around 5:40 PM."))
    }

    func getSnapshot(in context: Context, completion: @escaping (DayEntry) -> Void) {
        let now = Date()
        completion(DayEntry(date: now, face: face(loadSnapshot(), now: now, time: menuTime.string)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DayEntry>) -> Void) {
        let now = Date(), s = loadSnapshot()
        // one entry now and one at the next midnight, so yesterday's hours never sit on screen as today's
        let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(86400)
        let entries = [now, midnight].map { DayEntry(date: $0, face: face(s, now: $0, time: menuTime.string)) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(900))))
    }
}

private func hex(_ v: UInt32) -> Color {
    Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
}

struct WidgetView: View {
    let face: Face
    @Environment(\.colorScheme) private var scheme

    private var ring: Color { face.done ? hex(0x0ca30c) : (scheme == .dark ? hex(0x3987e5) : hex(0x2a78d6)) }
    private var goalInk: Color { scheme == .dark ? hex(0x4cd04c) : hex(0x006300) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text("Today").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let frac = face.frac {
                    ZStack {
                        Circle().stroke(ring.opacity(0.22), lineWidth: 4)
                        Circle().trim(from: 0, to: min(max(frac, 0), 1))
                            .stroke(ring, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(Int((frac * 100).rounded()))%")
                            .font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                            .minimumScaleFactor(0.7).lineLimit(1)
                    }
                    .frame(width: 36, height: 36)
                }
            }
            Text(face.hours)
                .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.6).lineLimit(1)
            if !face.goal.isEmpty { Text(face.goal).font(.subheadline).foregroundStyle(.secondary) }
            Spacer(minLength: 4)
            Text(face.line)
                .font(.caption.weight(face.reached ? .semibold : .regular))
                .foregroundStyle(face.reached ? AnyShapeStyle(goalInk) : AnyShapeStyle(.secondary))
                .lineLimit(2).minimumScaleFactor(0.85)
            if let asOf = face.asOf { Text(asOf).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "daymark://dashboard"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(face.spoken)
    }
}

@main
struct DaymarkWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: widgetKind, provider: Provider()) { WidgetView(face: $0.face) }
            .configurationDisplayName("Daymark")
            .description("Today's hours and when you'll reach your goal.")
            .supportedFamilies([.systemSmall])
    }
}
