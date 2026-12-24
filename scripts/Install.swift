import AppKit

// Install for the current user without changing preferences, hooks or shelf data.
let files = FileManager.default
let source = URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("dist/Mac.noindex/Jarvis Island.app")
let directory = files.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
let target = directory.appendingPathComponent(source.lastPathComponent)
let legacy = directory.appendingPathComponent("jiavis-island.app")
let identifier = "app.jiavis.island"

func fail(_ reason: String) -> Never {
    fputs("jiavis-island: \(reason)\n", stderr)
    exit(1)
}

func version(_ url: URL) -> [Int] {
    guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
          let bundle = Bundle(url: url), bundle.bundleIdentifier == identifier,
          let release = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
          let build = bundle.infoDictionary?["CFBundleVersion"] as? String,
          let number = Int(build) else { fail("无法确认应用身份或版本，未覆盖 " + url.path) }
    let parts = release.components(separatedBy: ".")
    let numbers = parts.compactMap { Int($0) }
    guard parts.count == 3, numbers.count == 3 else { fail("无法识别版本 " + release) }
    return numbers + [number]
}

func install() throws {
    let incoming = version(source)
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
    else { fail("应用目录是符号链接，请手动核对。") }
    for url in [target, legacy] {
        if (try? files.destinationOfSymbolicLink(atPath: url.path)) != nil {
            fail("未覆盖链接 " + url.path)
        }
        if files.fileExists(atPath: url.path), incoming.lexicographicallyPrecedes(version(url)) {
            fail("已安装较新版本，取消降级。")
        }
    }
    if let group = Bundle(url:target)?.object(forInfoDictionaryKey:"JarvisFinderGroup") as? String {
        let replacement = Bundle(url:source)?.object(forInfoDictionaryKey:"JarvisFinderGroup") as? String
        guard group == replacement,
              files.fileExists(atPath:source.appendingPathComponent("Contents/PlugIns/JarvisFinder.appex").path) else {
            fail("新版缺少原团队签名的访达扩展。请使用原团队签名构建，未覆盖当前应用。")
        }
    }
    let updating = files.fileExists(atPath: target.path)
    let stage = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                              appropriateFor: directory, create: true)
    defer { try? files.removeItem(at: stage) }
    let copy = stage.appendingPathComponent(source.lastPathComponent)
    try files.copyItem(at: source, to: copy)

    for app in NSRunningApplication.runningApplications(withBundleIdentifier: identifier) {
        guard let url = app.bundleURL?.standardizedFileURL,
              [source, target, legacy].map(\.standardizedFileURL).contains(url) else {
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
    if files.fileExists(atPath: legacy.path) {
        try files.trashItem(at: legacy, resultingItemURL: nil)
    }
    print("已安装 \(target.path)")
}

enum InstallError: Error { case anotherCopy }

do { try install() }
catch InstallError.anotherCopy { fail("请先退出正在运行的 Jarvis Island，再重新安装。") }
catch { fail(error.localizedDescription) }
