import AppKit
import IslandCore

let app = NSApplication.shared
#if DEBUG
if FinderFeature.isLab {
    let lab = FinderLab()
    app.delegate = lab
    withExtendedLifetime(lab) { app.run() }
    exit(0)
}
if CommandLine.arguments.contains("--self-check") {
    try SelfCheck.run()
    exit(0)
}
if CommandLine.arguments.contains("--watch-simulator") {
    try SelfCheck.watch(simulator:true)
    exit(0)
}
if CommandLine.arguments.contains("--render") {
    try MainActor.assumeIsolated { try Preview.render(URL(fileURLWithPath: CommandLine.arguments.last!)) }
    exit(0)
}
#endif

let delegate = AppDelegate()
app.delegate = delegate
app.run()
