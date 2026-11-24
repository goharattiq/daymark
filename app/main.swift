import AppKit

if CommandLine.arguments.contains("--test") {
    selfTest()
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--iconset"), i + 1 < CommandLine.arguments.count {
    do { try writeIconset(CommandLine.arguments[i + 1]) } catch { fatalError("iconset: \(error)") }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)  // no Dock icon
let controller = Controller()
app.delegate = controller
app.run()
