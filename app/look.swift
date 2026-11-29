import AppKit
import SwiftUI

// MARK: - Look (one palette for the menu bar, the menu and the dashboard window)

func rgb(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1) }
func dyn(_ light: UInt32, _ dark: UInt32) -> NSColor {
    NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
}
let blue = dyn(0x2a78d6, 0x3987e5), orange = dyn(0xeb6834, 0xd95926), good = rgb(0x0ca30c)
let pageColor = dyn(0xf3f3f0, 0x0f0f0e)  // dashboard page wash, laid over the window's vibrancy
let blueHover = dyn(0x5598e7, 0x6da7ec)
// ink: the same hues for small text, darker in light mode and lighter in dark mode. Measured against the rendered glass cards
// (about #e9e6e2 light, #312e2d dark) including a chip's 14% tint, each is at least 4.9:1 (WCAG AA needs 4.5). Fills, bars and icons keep the base colours.
let goodInk = dyn(0x006300, 0x4cd04c), orangeInk = dyn(0x963410, 0xf7a27c), blueInk = dyn(0x1b52a0, 0x86b8f2)
/// Grey text and icons. macOS's secondaryLabelColor (black at 50%) measures 3.8:1 on the light glass, so light mode uses
/// black at 60% (about 5.4:1). Dark mode keeps the system colour, which already measures 5.2:1. Grey fills keep Color.secondary.
let secondaryInk = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .secondaryLabelColor : NSColor.black.withAlphaComponent(0.6) }
let subtle = Color(nsColor: secondaryInk)

/// VoiceOver announcement for a change that happens away from where focus is (macOS 12 API).
func announce(_ text: String) {
    NSAccessibility.post(element: NSApp.mainWindow ?? NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
}

/// One name per category everywhere: the pickers, the legends and the rows.
func catName(_ c: String) -> String { c == "focus" ? "Focus" : c == "distraction" ? "Distraction" : "Neutral" }

/// First SF Symbol name this macOS has, so newer symbols fall back to older ones on macOS 12.
func symName(_ names: String...) -> String { names.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? names.last! }
func sym(_ names: String...) -> NSImage? {
    for n in names { if let i = NSImage(systemSymbolName: n, accessibilityDescription: nil) { return i } }
    return nil
}

func dot(_ c: NSColor) -> NSImage {
    NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
        c.setFill()
        NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)).fill()
        return true
    }
}

/// Menu bar glyph: a ring that fills toward the daily goal. Template, so it takes the menu bar's own tint.
func ringGlyph(_ frac: Double) -> NSImage {
    let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
        let box = r.insetBy(dx: 1.75, dy: 1.75)
        let track = NSBezierPath(ovalIn: box)
        track.lineWidth = 2
        NSColor.black.withAlphaComponent(0.3).setStroke()
        track.stroke()
        if frac > 0.01 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: NSPoint(x: r.midX, y: r.midY), radius: box.width / 2, startAngle: 90, endAngle: 90 - 360 * CGFloat(min(1, frac)), clockwise: true)
            arc.lineWidth = 2
            arc.lineCapStyle = .round
            NSColor.black.setStroke()
            arc.stroke()
        }
        return true
    }
    img.isTemplate = true
    return img
}

/// The brand mark, drawn flat: the day's ring with an orange marker at its head, on a blue squircle. The menu header uses it, and build.sh
/// falls back to it for the app icon when Xcode's actool isn't there to compile the layered AppIcon.icon (same geometry, keep them in step).
/// `margin` keeps the macOS icon grid (artwork 80% of the canvas).
func appIcon(_ side: CGFloat, margin: Bool = true) -> NSImage {
    NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
        let body = margin ? r.insetBy(dx: side * 0.1, dy: side * 0.1) : r, w = body.width
        let shape = NSBezierPath(roundedRect: body, xRadius: w * 0.225, yRadius: w * 0.225)
        if margin {
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.25)
            sh.shadowBlurRadius = w * 0.03
            sh.shadowOffset = NSSize(width: 0, height: -w * 0.012)
            sh.set()
            rgb(0x2940db).setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGradient(starting: rgb(0x599eff), ending: rgb(0x2940db))!.draw(in: shape, angle: -90)
        let c = NSPoint(x: body.midX, y: body.midY), rad = w * 0.238, lw = w * 0.1
        let head: CGFloat = 90 - 292  // the arc runs 292° clockwise from 12 o'clock
        let track = NSBezierPath(ovalIn: NSRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
        track.lineWidth = lw
        NSColor.white.withAlphaComponent(0.22).setStroke()
        track.stroke()
        let arc = NSBezierPath()
        arc.appendArc(withCenter: c, radius: rad, startAngle: 90, endAngle: head, clockwise: true)
        arc.lineWidth = lw
        arc.lineCapStyle = .round
        NSColor.white.setStroke()
        arc.stroke()
        let a = head * .pi / 180, k = w * 0.082
        let mark = NSBezierPath(ovalIn: NSRect(x: c.x + rad * cos(a) - k, y: c.y + rad * sin(a) - k, width: k * 2, height: k * 2))
        NSGradient(starting: rgb(0xffb14d), ending: rgb(0xff7d1f))!.draw(in: mark, angle: -90)
        return true
    }
}

/// PNGs for `iconutil -c icns` (build.sh). Runs before NSApplication starts, so it only draws.
func writeIconset(_ dir: String) throws {
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for pt in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = pt * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw Failure(errorDescription: "bitmap \(px)") }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            appIcon(CGFloat(px)).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
            NSGraphicsContext.restoreGraphicsState()
            guard let png = rep.representation(using: .png, properties: [:]) else { throw Failure(errorDescription: "png \(px)") }
            try png.write(to: URL(fileURLWithPath: "\(dir)/icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
        }
    }
}
