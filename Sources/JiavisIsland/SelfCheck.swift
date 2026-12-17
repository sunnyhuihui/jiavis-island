#if DEBUG
import AppKit
import SwiftUI
import IslandCore
import Carbon

/// Exercises AppKit data transfer, keyboard registration, and the real file event callback in isolation.
enum SelfCheck {
    private static func wait(for test: () -> Bool, seconds: TimeInterval = 6) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !test() && Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.025))
        }
        return test()
    }

    /// Catch stale LazyVStack rows when a different result takes the same position.
    /// Render the native view offscreen, without reading the desktop or using fixed pixel baselines.
    @MainActor private static func searchResults(_ model: Launcher, first: LinkTarget, second: LinkTarget) {
        let scene = NSHostingView(rootView: LauncherView(model: model).frame(width: 1096, height: 504))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1096, height: 504),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = scene
        func layout() {
            scene.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date() + 0.08)
            scene.layoutSubtreeIfNeeded()
        }
        func render(_ item: LinkTarget) -> Data {
            model.results = [item]
            layout()
            let image = scene.bitmapImageRepForCachingDisplay(in: scene.bounds)!
            scene.cacheDisplay(in: scene.bounds, to: image)
            return Data(bytes: image.bitmapData!, count: image.bytesPerRow * image.pixelsHigh)
        }
        layout()
        for picker in [true, false] {
            if picker { model.previewPicker(24, applications: [first, second]) }
            else { model.stopSearch(); model.searching = true; model.results = [first, second] }
            layout()
            let before = render(first)
            let changed = render(second)
            let restored = render(first)
            precondition(before != changed && changed != restored, "Search result row did not redraw")
        }
        model.stopSearch()
        window.contentView = nil
    }

    static func run() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("jiavis-ui-" + UUID().uuidString)
        try LocalData.ensure(temp)
        let suite = "app.jiavis.test." + UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: temp)
            settings.removePersistentDomain(forName: suite)
        }
        let file = temp.appendingPathComponent("备忘录.txt")
        try Data("preserve me".utf8).write(to: file)
        let target = try LinkTarget(file: file)
        precondition(ApplicationCatalog.aliases(target).contains("beiwanglu"))
        precondition(ApplicationCatalog.aliases(target).contains("bwl"))
        var dropped: LinkTarget?
        let provider = NSItemProvider(object: file as NSURL)
        DropReader.read([provider]) { result in dropped = try? result.get() }
        precondition(wait { dropped != nil }, "NSItemProvider file URL transfer failed")
        precondition(dropped?.resolve()?.standardizedFileURL == file.standardizedFileURL)
        let library = Library(root: temp)
        let model = IslandModel(library: library, defaults: settings)
        model.add(dropped!)
        precondition(model.shelf.count == 1)
        model.pin(model.shelf[0])
        let reloaded = IslandModel(library: Library(root: temp), defaults: settings)
        precondition(reloaded.shelf.first?.pinned == true)
        reloaded.remove(reloaded.shelf[0])
        precondition(reloaded.shelf.isEmpty && FileManager.default.fileExists(atPath: file.path))
        let site = URL(string: "https://example.com")!
        dropped = nil
        DropReader.read([NSItemProvider(object: site as NSURL)]) { result in dropped = try? result.get() }
        precondition(wait { dropped != nil } && dropped?.resolve() == site)
        print("✓ NSItemProvider 文件与网址、暂存恢复、置顶、移除、拼音及首字母搜索")

        let shelf = reloaded.library
        try shelf.add([target, LinkTarget(website:site.absoluteString, title:"参考资料")])
        let launcher = Launcher(library:shelf)
        launcher.query = "bwl"
        precondition(launcher.results == [target], "shelf search by initials")
        launcher.query = "example.com"
        precondition(launcher.results.first?.title == "参考资料", "search named URL by its domain")
        let menu = launcher.shelfMenu(for: 38)
        precondition(menu.numberOfItems == 2)
        menu.performActionForItem(at: 0)
        precondition(launcher.bindings[38] == target, "use shelf item as launcher binding")
        launcher.query = "备忘录"
        precondition(launcher.results == [target], "shelf and bindings must not duplicate a search result")
        try shelf.update([])
        precondition(Library(root: temp).bindings[38]?.resolve() == target.resolve())
        print("✓ 暂存区跨入口搜索、域名匹配、原生菜单绑定、去重与独立持久化")

        var catalog = ApplicationCatalog()
        let web = try LinkTarget(website:"example.com", title:"备忘录工具")
        catalog.targets = [web, target]
        precondition(catalog.search("bwl", first:[target,target]) == [target,web])
        precondition(catalog.search("example", first:[]) == [web])
        for size in [CGSize(width:700,height:360), CGSize(width:1096,height:504)] {
            for x in [35.0, size.width/2 - 33, size.width - 96] {
                let key = CGRect(x:x,y:100,width:66,height:74)
                let layout = PickerLayout(key:key,size:size)
                precondition(CGRect(origin:.zero,size:size).contains(layout.frame))
                precondition(!layout.frame.intersects(key))
            }
        }
        launcher.pickApplication(38)
        precondition(launcher.pickerKey == 38)
        precondition(wait { !launcher.indexing }, "application index never completed")
        launcher.query = "Calculator"
        precondition(launcher.results.first?.location.lastPathComponent == "Calculator.app")
        let calc = launcher.results[0]
        precondition(launcher.results.allSatisfy { $0.kind == .application })
        launcher.select(calc)
        precondition(launcher.bindings[38] == calc && launcher.pickerKey == nil)
        launcher.pickApplication(0)
        launcher.stopSearch()
        precondition(launcher.pickerKey == nil && launcher.bindings[0] == nil)
        print("✓ 页内应用选择、边界定位、搜索排序、绑定持久化和取消")

        MainActor.assumeIsolated {
            searchResults(Launcher(library: shelf), first: calc, second: target)
        }
        print("✓ 应用浮层与空格搜索在同一位置切换结果时重新绘制")

        let migration = UserDefaults(suiteName:suite + ".upgrade")!
        defer { migration.removePersistentDomain(forName:suite + ".upgrade") }
        migration.set(try JSONEncoder().encode(Shortcut.fallback), forKey:"shortcut")
        precondition(HotKeys(settings:migration).binding.solo == .option)
        migration.set(true, forKey:"soloShortcutVersion")
        precondition(HotKeys(settings:migration).binding == .fallback)

        let shortcut = Shortcut(code: 104, modifiers: NSEvent.ModifierFlags([.control,.option,.shift,.command]).rawValue)
        settings.set(try JSONEncoder().encode(shortcut), forKey: "shortcut")
        let keys = HotKeys(settings: settings)
        keys.start()
        precondition(keys.isRegistered, "test hotkey unavailable")
        let conflict = HotKeys(settings: settings)
        conflict.start()
        precondition(conflict.issue != nil && !conflict.isRegistered, "expected duplicate shortcut conflict")
        keys.stop()
        conflict.register(shortcut)
        precondition(conflict.isRegistered && conflict.issue == nil, "could not re-register shortcut")
        conflict.stop()
        print("✓ Carbon 快捷键注册、冲突反馈及释放")

        let reader = ActivityReader(home: temp)
        for root in reader.locations { try LocalData.ensure(root) }
        var received: [AgentSession]?
        var alerts: [AgentSession] = []
        let monitor = ActivityMonitor(home: temp, root: temp) { values, messages in
            received = values
            alerts.append(contentsOf: messages)
        }
        monitor.start()
        defer { monitor.stop() }
        precondition(wait { received != nil })
        let bridge = Bridge(root: temp)
        _ = try bridge.process(["session_id":"check"], provider: "custom", event: "working")
        precondition(wait { received?.first?.state == .working }, "FSEvents: new session not detected")
        _ = try bridge.process(["session_id":"check"], provider: "custom", event: "completed")
        precondition(wait { alerts.first?.state == .completed }, "FSEvents: completion not detected")
        let path = reader.locations[0].appendingPathComponent("rollout-test.jsonl")
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let data = "{\"type\":\"event_msg\",\"timestamp\":\"\(timestamp)\",\"payload\":{\"type\":\"task_started\"}}\n"
        try Data(data.utf8).write(to: path)
        precondition(wait { received?.first?.provider == "Codex" }, "FSEvents: log not detected")
        precondition(alerts.count == 1)
        var prefs = AgentSources()
        prefs.disabled = [.codex]
        monitor.configure(prefs)
        precondition(wait { received?.contains { $0.provider == "Codex" } == false }, "live opt-out")
        monitor.configure(AgentSources())
        precondition(wait { received?.contains { $0.provider == "Codex" } == true }, "live reconnect")
        precondition(alerts.count == 1, "no replay on reconnect")
        print("✓ FSEvents 实时采集、热切换、会话状态变化及单次完成提醒")
    }
}
#endif
