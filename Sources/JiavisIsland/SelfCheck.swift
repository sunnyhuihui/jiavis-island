#if DEBUG
import AppKit
import SwiftUI
import IslandCore
import Carbon

/// Exercises AppKit data transfer, keyboard registration, and the real file event callback in isolation.
enum SelfCheck {
    static func wait(for test: () -> Bool, seconds: TimeInterval = 6) -> Bool {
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

    private static func launcherSettings(_ root: URL, suite: String) throws {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func load() -> IslandModel {
            IslandModel(library: Library(root: root), defaults: defaults)
        }
        let model = load()
        let inactive = HotKeys(settings: defaults)
        precondition(!model.launcherEnabled && !inactive.isRunning)
        inactive.record()
        inactive.register(.standard)
        inactive.updateBindings([18])
        precondition(!inactive.recording && inactive.actions.isEmpty && !inactive.listening)
        precondition(defaults.object(forKey: "shortcut") == nil && !load().launcherEnabled)
        model.introduce(inactive.summary)
        precondition(model.introduction == "查看 Agent 会话")
        var transitions: [Bool] = []
        model.launcherChanged = { transitions.append($0) }
        model.launcherEnabled = true
        model.launcherEnabled = true
        precondition(load().launcherEnabled && model.introduction == nil && transitions == [true])
        let target = try LinkTarget(website: "https://example.org")
        try model.library.bind(18, target: target)
        let saved = Shortcut(code: 38, modifiers: NSEvent.ModifierFlags.command.rawValue)
        defaults.set(try JSONEncoder().encode(saved), forKey: "shortcut")
        defaults.set(true, forKey: "soloShortcutVersion")
        defaults.set(false, forKey: "optionDirect")
        defaults.set(true, forKey: "optionWindows")
        model.launcherEnabled = false
        precondition(transitions == [true, false])
        let restarted = load()
        precondition(!restarted.launcherEnabled, "a saved shortcut cannot override an explicit opt-out")
        restarted.launcherEnabled = true
        let restored = HotKeys(settings: defaults)
        precondition(restored.binding == saved && !restored.directEnabled && restored.windowsEnabled)
        precondition(load().library.bindings[18] == target)
        defaults.removeObject(forKey: "launcherEnabled")
        precondition(load().launcherEnabled, "keep the launcher for existing installations")
        defaults.removeObject(forKey: "soloShortcutVersion")
        precondition(load().launcherEnabled, "retain pre-migration shortcuts")
        print("✓ 新装默认关闭、旧版迁移、重启保持选择和键位保留")
    }

    @MainActor private static func updateChecks(_ root: URL, suite: String) throws {
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let json = """
        [{"tag_name":"v0.7.2","draft":false,"prerelease":true,"published_at":"2026-12-21",
          "body":"\(String(repeating: "更新说明。", count: 180))","assets":[]}]
        """
        let release = try IslandRelease.latest(in: Data(json.utf8), after: "0.7.1")!
        let file = root.appendingPathComponent("missing.dmg")
        var checks = 0, downloads = 0
        var presentations: [Bool] = []
        func make() -> SoftwareUpdate {
            let updates = SoftwareUpdate(version: "0.7.1", defaults: defaults, latest: { version in
                precondition(version == "0.7.1")
                checks += 1
                return release
            }, download: { _ in downloads += 1; return file })
            updates.show = { presentations.append($0) }
            return updates
        }
        let updates = make()
        precondition(updates.automatic)
        let panel = UpdatePanel(updates: updates, book: Artwork(root: root))
        let controller = NSHostingController(rootView: panel)
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let initialHeight = controller.view.fittingSize.height
        updates.checkAtLaunch()
        updates.checkAtLaunch()
        precondition(wait { updates.phase == .ready(file) })
        precondition(checks == 1 && downloads == 1 && presentations == [false])
        precondition(wait {
            controller.view.layoutSubtreeIfNeeded()
            let size = controller.view.fittingSize
            return size.width >= 450 && size.height > initialHeight + 140 && size.height < 600
                && controller.view.frame.height >= size.height - 1
        }, "expanding the notes must leave room for the install button")
        updates.openPackage()
        precondition(wait { if case .failed = updates.phase { return true }; return false },
                     "never open a missing or modified download")
        updates.automatic = false
        let restarted = make()
        restarted.checkAtLaunch()
        precondition(!restarted.automatic && restarted.phase == .idle && checks == 1)
        restarted.check()
        restarted.check()
        precondition(wait { restarted.phase == .ready(file) })
        precondition(checks == 2 && downloads == 2 && presentations.last == true)
        restarted.automatic = true
        let signed = SoftwareUpdate(version:"0.7.1",defaults:defaults,keepsFinderSignature:true,
                                    latest:{ _ in release },download:{ _ in preconditionFailure("signed extension would be lost") })
        signed.checkAtLaunch()
        precondition(wait { signed.phase == .sameSignatureRequired && signed.release?.version == release.version && signed.release?.notes == release.notes })
        let current = SoftwareUpdate(version: "0.7.1", defaults: defaults, latest: { _ in nil })
        current.show = { _ in preconditionFailure("silent when already current") }
        current.checkAtLaunch()
        precondition(wait { current.phase == .current })
        let offline = SoftwareUpdate(version: "0.7.1", defaults: defaults, latest: { _ in throw URLError(.notConnectedToInternet) })
        offline.show = { _ in preconditionFailure("no launch alert on connection failure") }
        offline.checkAtLaunch()
        precondition(wait { if case .failed = offline.phase { return true }; return false })
        var pending: CheckedContinuation<IslandRelease?, Never>?
        let slow = SoftwareUpdate(version: "0.7.1", defaults: defaults, latest: { _ in
            await withCheckedContinuation { pending = $0 }
        })
        slow.show = { _ in preconditionFailure("late response must not reopen the window") }
        slow.checkAtLaunch()
        precondition(wait { pending != nil })
        slow.automatic = false
        pending?.resume(returning: release)
        RunLoop.main.run(until: Date() + 0.06)
        precondition(slow.phase == .idle && slow.release == nil)
        for url in ["http://release-assets.githubusercontent.com/a", "https://github.com.evil.test/a",
                    "https://user@objects.githubusercontent.com/a", "https://example.org/fake.dmg"] {
            precondition(!GitHubUpdates.Redirects.allowed(URL(string: url)!))
        }
        precondition(GitHubUpdates.Redirects.allowed(URL(string: "https://release-assets.githubusercontent.com/a")!))
        print("✓ 启动单次检查、手动更新、取消、无网络静默、更新弹窗布局及缓存复验")
    }

    private static func directKeys(_ keys: HotKeys, shortcut: Shortcut) {
        let blocker = GlobalHotKeys()
        blocker.start()
        defer { blocker.stop() }
        // A user may already be running the release. Do not displace any of its shortcuts.
        guard let code = Keyboard.rows.joined().first(where: { $0 != Keyboard.grave && blocker.install(.option($0)) })
        else {
            print("– No free Option chord for the system conflict check")
            return
        }
        let chord = Shortcut.option(code)
        let id = chord.identifier
        var calls = 0
        blocker.perform = { value in precondition(value == chord); calls += 1 }
        // Send an in-process Carbon notification, never a system keyboard event.
        func deliver(_ kind: Int) {
            var event: EventRef?
            var hotkey = EventHotKeyID(signature:0x4a495653,id:id)
            let status = CreateEvent(nil,OSType(kEventClassKeyboard),UInt32(kind),GetCurrentEventTime(),0,&event)
            precondition(status == noErr)
            guard let event else { preconditionFailure("missing hotkey notification") }
            defer { ReleaseEvent(event) }
            precondition(SetEventParameter(event, EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
                                           MemoryLayout<EventHotKeyID>.size,&hotkey) == noErr)
            precondition(SendEventToEventTarget(event,GetApplicationEventTarget()) == noErr)
        }
        deliver(kEventHotKeyPressed)
        deliver(kEventHotKeyPressed)
        precondition(calls == 1, "key repeat cannot toggle back")
        deliver(kEventHotKeyReleased)
        deliver(kEventHotKeyPressed)
        precondition(calls == 2, "no time-based debounce")
        // App Exposé can consume the release while it owns keyboard focus.
        blocker.modifiersChanged(.option)
        deliver(kEventHotKeyPressed)
        precondition(calls == 2, "physical repeat is still held")
        blocker.modifiersChanged([])
        deliver(kEventHotKeyPressed)
        precondition(calls == 3, "lost key up must not eat the next Option press")
        blocker.released(code)
        deliver(kEventHotKeyPressed)
        precondition(calls == 4,"release the key while still holding Option")
        deliver(kEventHotKeyReleased)
        keys.directEnabled = true
        keys.updateBindings([code])
        precondition(keys.conflicts == [chord.title] && keys.actions.isEmpty && keys.isRegistered)
        blocker.retain([])
        precondition(!blocker.handle(id,down:true), "a retired hotkey cannot act")
        keys.updateBindings([code])
        precondition(keys.actions == [code:.target(code)] && keys.conflicts.isEmpty)
        keys.record()
        precondition(blocker.install(chord), "recording suspends Option chords")
        blocker.retain([])
        keys.cancelRecording()
        precondition(!blocker.install(chord), "recording cancellation restores the chord")
        keys.register(chord)
        precondition(keys.isRegistered && keys.actions[code] == nil, "explicit launcher shortcut takes precedence")
        keys.register(shortcut)
        precondition(keys.actions[code] == .target(code))
        keys.updateBindings([])
        precondition(blocker.install(chord), "removing a binding frees the key")
        blocker.retain([])
        keys.updateBindings([code])
        keys.directEnabled = false
        precondition(keys.actions.isEmpty && blocker.install(chord), "opt-out releases all direct shortcuts")
        blocker.retain([])
        keys.directEnabled = true
        keys.windowsEnabled = true
        let windows = Shortcut.option(Keyboard.grave)
        let ownsWindows = keys.actions[Keyboard.grave] == .windows
        var advertised = keys.actions
        keys.actionsChanged = { advertised = $0 }
        keys.stop()
        precondition(!keys.isRunning && !keys.isRegistered && !keys.listening && !keys.recording)
        precondition(keys.actions.isEmpty && advertised.isEmpty && keys.conflicts.isEmpty && keys.issue == nil)
        precondition(blocker.install(shortcut) && blocker.install(chord), "master switch releases both kinds of shortcuts")
        if ownsWindows { precondition(blocker.install(windows), "master switch releases App Exposé") }
        keys.updateBindings([code])
        keys.register(shortcut)
        keys.record()
        precondition(!keys.recording && keys.issue == nil && keys.conflicts.isEmpty)
        blocker.retain([])
        for _ in 0..<3 {
            keys.start(bindings: [code])
            precondition(keys.isRegistered && advertised[code] == .target(code))
            if ownsWindows { precondition(advertised[Keyboard.grave] == .windows) }
            keys.record()
            keys.stop()
            keys.stop()
            precondition(!keys.recording && advertised.isEmpty && !keys.isRegistered)
            precondition(blocker.install(shortcut) && blocker.install(chord), "stopping while recording leaves keys free")
            blocker.retain([])
        }
        print("✓ 总开关释放全局快捷键、直达与窗口键，录制中关闭和反复开关")
        print("✓ 按键去重、快速连按、冲突隔离、录制恢复、绑定和释放")
    }

    private static func windowFilter() {
        func row(_ pid: pid_t, _ layer: Int = 0, width: Double = 360, alpha: Double = 1) -> [String:Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: CGRect(x:0,y:0,width:width,height:240).dictionaryRepresentation]
        }
        let rows = [row(10),row(21),row(10),row(10,5),row(10,width:1),row(10,alpha:0),row(10),[:]]
        precondition(AppWindows.count(rows,pid:10) == 3, "other apps and transient panels must be excluded")
        precondition(AppWindows.count(rows,pid:21) == 1 && AppWindows.count(rows,pid:42) == 0)
        print("✓ 按前台应用隔离普通窗口，排除浮层、透明窗口和占位窗口")
    }

    static func checkMovement(_ root: URL) throws {
        let lib = Library(root:root)
        let a = try LinkTarget(website:"https://example.com/a")
        let b = try LinkTarget(website:"https://example.com/b")
        try lib.bind(20,target:a)
        try lib.bind(21,target:b)
        let model = Launcher(library:lib)
        model.side = 68
        model.gap = 9
        let center = CGPoint(x:34,y:38)
        let pos = model.dropKey(from:20,point:CGPoint(x:center.x+77,y:center.y))
        precondition(pos == 21 && model.dropKey(from:21,point:CGPoint(x:center.x-77,y:center.y)) == 20)
        precondition(model.dropKey(from:20,point:CGPoint(x:34+0.33*77,y:38+85)) == 15)
        precondition(model.dropKey(from:20,point:CGPoint(x:10000,y:20)) == nil)
        model.move(from:20,to:21)
        precondition(model.bindings[20] == b && model.bindings[21] == a)
        model.move(from:21,to:23)
        model.move(from:21,to:20)
        precondition(model.bindings[21] == nil && model.bindings[20] == b && model.bindings[23] == a)
        precondition(Library(root:root).bindings == model.bindings)
        let notes = try LinkTarget(file:URL(fileURLWithPath:"/System/Applications/Notes.app"))
        try lib.bindDrop([notes,a],startingAt:21)
        precondition(lib.bindings[21] == notes && lib.bindings[23] == a && lib.bindings[22] == a)
        precondition(lib.bindings == Library(root:root).bindings)
        let notesURL = URL(fileURLWithPath:"/System/Applications/Notes.app")
        let calendarURL = URL(fileURLWithPath:"/System/Applications/Calendar.app")
        let calendar = try LinkTarget(file:calendarURL)
        let providers = [notesURL,calendarURL].map { NSItemProvider(object:$0 as NSURL) }
        var changed = 0
        model.bindingsChanged = { _ in changed += 1 }
        precondition(DropReader.bind(providers,to:18,model:model))
        precondition(wait { model.bindings[18] == notes && model.bindings[19] == calendar })
        precondition(changed == 1,"multi-app drop registers once, in Finder order")
        model.move(from:18,to:19)
        precondition(changed == 1 && model.bindings[18] == calendar && model.bindings[19] == notes,
                     "swapping two bound keys needs no global registration")
        let before = lib.bindings
        do {
            try lib.bindDrop(Array(repeating:notes,count:Keyboard.keys.count),startingAt:21)
            preconditionFailure("accepted overflowing multi-drop")
        } catch ShortcutError.insufficientKeys {}
        precondition(lib.bindings == before && Library(root:root).bindings == before)
        precondition(DropReader.bind([NSItemProvider(),providers[0]],to:23,model:model))
        precondition(!model.message.isEmpty && lib.bindings == before)
        print("✓ Drag swaps, empty targets, physical key recovery, ordered Finder drops and overflow rollback")
    }

    private static func checkPhoneGrants(_ root: URL) throws {
        let suite = "app.jiavis.grants." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let key = RelayBox.makeKey()
        let other = RelayBox.makeKey()
        let store = PhoneGrantStore(key:key,defaults:prefs)
        func launch() -> IslandModel {
            let model = IslandModel(library:Library(root:root),defaults:prefs)
            model.interactive = true
            model.phone.attachGrants(key,restoring:true)
            model.watch.startPhone()
            return model
        }
        let old = launch()
        precondition(!old.phone.issueTasks && !old.watch.replies && !old.phone.openShortcuts)
        old.phone.applyAccess(.workbench)
        precondition(store.load() == .workbench)
        old.phone.prepareForQuit()
        old.watch.disconnect()
        precondition(store.load() == .workbench)
        precondition(PhoneGrantStore(key:other,defaults:prefs).load() == nil)
        let second = launch()
        precondition(second.watch.includeProject && second.phone.readMessages && second.phone.previewFiles)
        precondition(second.phone.issueTasks && second.phone.turnControl && second.phone.openShortcuts && second.watch.replies)
        second.watch.errorAlerts = false
        second.phone.previewFiles = false
        second.phone.openShortcuts = false
        second.phone.prepareForQuit()
        second.watch.disconnect()
        let third = launch()
        precondition(!third.phone.previewFiles && !third.phone.openShortcuts && !third.watch.errorAlerts)
        precondition(third.phone.issueTasks && third.watch.replies)
        third.watch.includeProject = false
        precondition(!third.phone.readMessages && !third.phone.issueTasks && !third.phone.turnControl && !third.watch.replies)
        third.interactive = false
        third.phone.applyAccess(.workbench)
        precondition(!third.watch.replies && store.load()?.replies == false)
        third.hideProjects = true
        precondition(store.load() == nil && third.watch.link == .off)
        third.hideProjects = false
        store.save(.workbench)
        var saved = prefs.data(forKey:PhoneGrantStore.name)!
        saved[0] ^= 1
        prefs.set(saved,forKey:PhoneGrantStore.name)
        precondition(store.load() == nil)
        let after = launch()
        precondition(!after.phone.readMessages && !after.watch.replies)
        after.watch.disconnect()
        precondition(store.load() == nil)
        print("✓ iPhone 与随行手表 · 原配对迁移、重启、关闭选择、换机隔离与撤销")
    }

    private static func checkFinderAppearance(_ root: URL, _ defaults: UserDefaults) throws {
        let paste = NSPasteboard.withUniqueName()
        let bar = FinderBar(pasteboard:paste)
        let panel = AddressPanel(bar)
        let other = NSPanel(contentRect:.zero,styleMask:.borderless,backing:.buffered,defer:false)
        let model = IslandModel(library:Library(root:root),defaults:defaults)
        model.style(other)
        let saved = NSApp.appearance
        let original = model.theme
        defer {
            model.theme = original
            NSApp.appearance = saved
            panel.close()
            paste.releaseGlobally()
        }
        bar.newFiles = { _ in NSMenu() }
        bar.display(URL(fileURLWithPath:"/Users/Jarvis/Projects/设计资料/移动端/交付",isDirectory:true))
        for system in [NSAppearance.Name.darkAqua,.aqua,.darkAqua] {
            NSApp.appearance = NSAppearance(named:system)
            let dark = system == .darkAqua
            model.theme = dark ? .light : .dark
            precondition(other.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) != system)
            precondition(panel.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == system)
            for embedded in [false,true] {
                bar.inToolbar = embedded
                bar.layoutSubtreeIfNeeded()
                let image = bar.bitmapImageRepForCachingDisplay(in:bar.bounds)!
                bar.effectiveAppearance.performAsCurrentDrawingAppearance { bar.cacheDisplay(in:bar.bounds,to:image) }
                let fill = image.colorAt(x:image.pixelsWide*79/100,y:image.pixelsHigh/2)!.usingColorSpace(.sRGB)!
                precondition(dark ? fill.redComponent < 0.25 : fill.redComponent > 0.95)
                // Check rendered glyphs, too. A resolved light-mode tint can
                // otherwise persist on a dark background after switching.
                let xRange = (image.pixelsWide*86/100)..<(image.pixelsWide*96/100)
                let yRange = (image.pixelsHigh/4)..<(image.pixelsHigh*3/4)
                let contrast = xRange.contains { x in
                    yRange.contains { y in
                        let pixel = image.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!
                        return dark ? pixel.redComponent > 0.56 : pixel.redComponent < 0.56
                    }
                }
                precondition(contrast)
                if let path = ProcessInfo.processInfo.environment["JIAVIS_TEST_RENDER"] {
                    let output = URL(fileURLWithPath:path,isDirectory:true)
                    let name = (embedded ? "toolbar-" : "strip-") + (dark ? "dark" : "light")
                    try image.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent(name + ".png"))
                }
            }
        }
        let provider = FinderPermissionHelper.provider(for:Bundle.main.bundleURL)
        precondition(provider.hasItemConformingToTypeIdentifier("public.file-url"))
        var file: URL?
        DropReader.read([provider]) { result in file = try? result.get().resolve() }
        precondition(wait { file != nil } && file?.path == Bundle.main.bundlePath)
        let helper = FinderPermissionPanel()
        precondition(helper.isMovableByWindowBackground && !helper.hidesOnDeactivate && helper.level == .floating)
        helper.close()
        print("✓ 访达 · 系统深浅切换、反向皮肤、两种布局的实绘背景、置顶授权助手与应用路径拖放")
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
        try launcherSettings(temp.appendingPathComponent("launcher"), suite: suite + ".launcher")
        try MainActor.assumeIsolated { try updateChecks(temp, suite: suite + ".updates") }
        try checkModel(temp,settings)
        try checkPhoneGrants(temp)
        try checkReplies(temp)
        try phoneDocuments(temp)
        try FinderBar.exercise(in:temp)
        try checkFinderAppearance(temp,settings)
        try watch()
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
        try checkMovement(temp.appendingPathComponent("keys"))
        let library = Library(root: temp)
        let model = IslandModel(library: library, defaults: settings)
        var collapsed = 0
        model.close = { precondition(Thread.isMainThread); collapsed += 1 }
        let launchQueue = DispatchQueue(label:"app.jiavis.check.workspace")
        launchQueue.async {
            model.finishAgentJump("WorkBuddy",opened:true)
            model.finishAgentJump("Antigravity",opened:false)
        }
        precondition(wait(for:{ collapsed == 1 && model.error == "无法打开 Antigravity" }))
        model.error = nil
        model.close = {}
        print("✓ Launch Services · panel collapse and launch failure on main queue")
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
        directKeys(keys, shortcut:shortcut)
        windowFilter()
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
        var output = [[SessionStep]]()
        monitor.inspect(received!.first!.id,limit:40) { steps,_ in output.append(steps) }
        precondition(wait { output.count == 1 } && output.first?.isEmpty == true)
        let extra = "{\"type\":\"event_msg\",\"timestamp\":\"\(timestamp)\",\"payload\":{\"type\":\"agent_message\",\"message\":\"hello\"}}\n"
        let fileHandle = try FileHandle(forWritingTo:path)
        try fileHandle.seekToEnd()
        try fileHandle.write(contentsOf:Data(extra.utf8))
        try fileHandle.close()
        precondition(wait { output.last?.last?.text == "hello" },"selected detail did not refresh")
        monitor.inspect(nil,limit:0) { _,_ in preconditionFailure("detail callback after close") }
        print("✓ 展开会话后跟随真实文件事件更新详情")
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
