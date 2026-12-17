import AppKit

// Install for the current user without changing preferences, hooks or shelf data.
let files = FileManager.default
let source = URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("dist/jiavis-island.app")
let directory = files.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
let target = directory.appendingPathComponent(source.lastPathComponent)
let identifier = "app.jiavis.island"

func fail(_ reason: String) -> Never {
    fputs("jiavis-island: \(reason)\n", stderr)
    exit(1)
}

func install() throws {
    guard Bundle(url: source)?.bundleIdentifier == identifier else { fail("请先运行 make build。") }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let updating = files.fileExists(atPath: target.path)
    if updating && (Bundle(url: target)?.bundleIdentifier != identifier ||
                    (try? target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != false) {
        fail("目标位置已有其他应用或链接，未覆盖 \(target.path)。")
    }
    let stage = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                              appropriateFor: directory, create: true)
    defer { try? files.removeItem(at: stage) }
    let copy = stage.appendingPathComponent(source.lastPathComponent)
    try files.copyItem(at: source, to: copy)

    for app in NSRunningApplication.runningApplications(withBundleIdentifier: identifier) {
        guard let url = app.bundleURL?.standardizedFileURL,
              [source, target].map(\.standardizedFileURL).contains(url) else {
            throw InstallError.anotherCopy
        }
        app.terminate()
        let limit = Date() + 5
        while !app.isTerminated && Date() < limit { RunLoop.main.run(until: Date() + 0.08) }
        guard app.isTerminated else { throw InstallError.anotherCopy }
    }
    if updating {
        _ = try files.replaceItemAt(target, withItemAt: copy, options: .usingNewMetadataOnly)
    } else {
        try files.moveItem(at: copy, to: target)
    }
    print("已安装 \(target.path)")
}

enum InstallError: Error { case anotherCopy }

do { try install() }
catch InstallError.anotherCopy { fail("请先退出正在运行的 jiavis-island，再重新安装。") }
catch { fail(error.localizedDescription) }
