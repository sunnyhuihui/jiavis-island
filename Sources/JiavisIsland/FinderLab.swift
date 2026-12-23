#if DEBUG
import AppKit
import SwiftUI
import IslandCore

/// A separate launch mode of the same target. It has its own application
/// identifier and data directory, and never starts the phone relay or hotkeys.
final class FinderLab: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var prefs: Preferences?
    private var destination: URL?
    private var example: FinderExample?
    private var status: NSStatusItem?

    private var specimen: URL {
        FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
            .appendingPathComponent("Jarvis 访达试用/设计资料/移动端/交付",isDirectory:true)
    }

    @MainActor func openFolder() {
        guard destination == nil else { return }
        let folder = specimen
        do {
            guard folder.resolvingSymlinksInPath().path == folder.path else { throw FinderCreate.Problem.unsupported }
            try LocalData.ensure(folder)
            if !NSWorkspace.shared.open(folder) { throw FinderCreate.Problem.access }
        } catch { NSAlert(error:error).runModal() }
    }

    @MainActor func showExample() {
        guard let prefs, prefs.finder.options.enabled, destination == nil else { return }
        let feature = prefs.finder
        do {
            if example == nil { example = try FinderExample(feature:feature,location:prefs.model.library.root) }
            example?.show()
        } catch { NSAlert(error:error).runModal() }
    }

    private func showSettings() {
        guard destination == nil else { return }
        prefs?.show(finderPage:true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    private func installMenu() {
        let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName:"folder.badge.gearshape",accessibilityDescription:nil)
        item.button?.imagePosition = .imageLeading
        item.button?.title = "访达增强"
        item.button?.toolTip = "Jarvis Island · 访达增强设置与开关"
        item.button?.setAccessibilityLabel("访达增强")
        let menu = NSMenu(title:"访达增强")
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        status = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let feature = prefs?.finder else { return }
        menu.removeAllItems()
        func toggle(_ title: String, _ key: WritableKeyPath<FinderOptions,Bool>) {
            let item = ActionItem(title) { [weak feature] in
                guard let feature, key == \.enabled || feature.options.enabled else { return }
                feature.change { $0[keyPath:key].toggle() }
            }
            item.state = feature.options[keyPath:key] ? .on : .off
            item.isEnabled = feature.canSave && (key == \.enabled || feature.options.enabled)
            menu.addItem(item)
        }
        toggle("启用访达增强",\.enabled)
        menu.addItem(.separator())
        toggle("顶部地址栏",\.address)
        toggle("右键新建文件",\.newFile)
        menu.addItem(.separator())
        menu.addItem(ActionItem("访达增强设置…",symbol:"gearshape",key:",") { [weak self] in self?.showSettings() })
        menu.addItem(ActionItem("退出访达试用",symbol:"power",key:"q") { NSApp.terminate(nil) })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of:"--capture"), args.indices.contains(index+1) {
            destination = URL(fileURLWithPath:args[index+1],isDirectory:true)
        }
        let root = destination?.appendingPathComponent("ui-data") ?? FileManager.default
            .urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Jarvis Finder Lab")
        let model = IslandModel(library:Library(root:root))
        let config = Preferences(model:model,hotkeys:HotKeys(),home:root)
        prefs = config
        let edit = NSMenu(title:"编辑")
        for (label,action,key) in [("撤销","undo:","z"),("剪切","cut:","x"),("复制","copy:","c"),
                                   ("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:label,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        let main = NSMenu()
        main.addItem(NSMenuItem())
        let close = NSMenu(title:"访达原型")
        close.addItem(ActionItem("访达增强设置…",key:",") { [weak self] in self?.showSettings() })
        close.addItem(ActionItem("关闭窗口",key:"w") { NSApp.keyWindow?.performClose(nil) })
        close.addItem(.separator())
        close.addItem(withTitle:"退出访达原型",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        main.items.first?.submenu = close
        main.addItem(NSMenuItem())
        main.items.last?.submenu = edit
        NSApp.mainMenu = main
        if destination == nil {
            installMenu()
            showSettings()
            if args.contains("--exercise-finder") {
                let feature = config.finder
                Task { @MainActor in
                    await FinderTrial.run(feature,folder:self.specimen,output:root.appendingPathComponent("LiveTrial")) {
                        self.openFolder()
                    }
                }
            }
        }
        else {
            config.selectFinderPreview()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds:1_200_000_000)
                await self.render()
            }
        }
    }

    /// Only run against the isolated, disposable --capture preferences.
    @MainActor private func exerciseStatusMenu(_ feature: FinderFeature) {
        let original = feature.options
        let menu = NSMenu()
        menu.autoenablesItems = false
        let items: [(Int,WritableKeyPath<FinderOptions,Bool>)] = [(0,\.enabled),(2,\.address),(3,\.newFile)]
        for bits in 0..<8 {
            feature.change {
                $0.enabled = bits & 4 != 0
                $0.address = bits & 2 != 0
                $0.newFile = bits & 1 != 0
            }
            let before = feature.options
            menuNeedsUpdate(menu)
            precondition(menu.items.contains { $0.title == "访达增强设置…" && $0.isEnabled })
            for (index,key) in items {
                let item = menu.items[index]
                precondition(item.state == (before[keyPath:key] ? .on : .off))
                precondition(item.isEnabled == (key == \.enabled || before.enabled))
                if item.isEnabled {
                    menu.performActionForItem(at:index)
                    precondition(feature.options[keyPath:key] != before[keyPath:key])
                    menu.performActionForItem(at:index)
                }
                precondition(feature.options == before)
            }
        }
        feature.change { $0 = original }
    }

    @MainActor private func render() async {
        guard let prefs, let destination else { exit(2) }
        let feature = prefs.finder
        do {
            let view = PreferencesView(prefs:prefs,model:prefs.model,keys:prefs.hotkeys)
            for (label,scheme) in [("light",ColorScheme.light),("dark",ColorScheme.dark)] {
                try Preview.save(view,to:destination.appendingPathComponent("finder-settings-\(label).png"),scheme:scheme)
                try Preview.save(FinderBarExamples(),to:destination.appendingPathComponent("finder-paths-\(label).png"),scheme:scheme)
            }
            if CommandLine.arguments.contains("--sample-check") {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at:temp) }
                exerciseStatusMenu(feature)
                let example = try FinderExample(feature:feature,location:temp)
                try example.exercise(feature:feature,capture:destination)
                if CommandLine.arguments.contains("--display-check") {
                    try await example.exerciseDisplays(to:destination.appendingPathComponent("displays.json"))
                }
            }
            let result: [String:Any] = ["extension":feature.menuEnabled,"accessibility":feature.accessibility,
                "automation":feature.automation ?? -1,"testChannel":feature.ready,"options":feature.options.enabled,
                "bar":feature.options.showsAddress,"menu":feature.options.offersFiles]
            try JSONSerialization.data(withJSONObject:result).write(to:destination.appendingPathComponent("status.json"),options:.atomic)
            feature.stop()
            NSApp.terminate(nil)
        } catch { print("Finder capture failed",error.localizedDescription); exit(2) }
    }
    func applicationWillTerminate(_ notification: Notification) { prefs?.finder.stop() }
}

struct BarSample: NSViewRepresentable {
    let path: String
    var root: URL?
    func makeNSView(context: Context) -> FinderBar { FinderBar(root:root) }
    func updateNSView(_ view: FinderBar, context: Context) { view.display(URL(fileURLWithPath:path,isDirectory:true)) }
}

private struct FinderBarExamples: View {
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Label("访达增强",systemImage:"folder.badge.gearshape").font(.title2.weight(.semibold))
            Text("逐级跳转").foregroundStyle(Color.muted)
            BarSample(path:"/Users/Studio/Documents/Jarvis/产品设计").frame(width:670,height:32)
            Text("长路径折叠").foregroundStyle(Color.muted)
            BarSample(path:"/Users/Studio/Documents/Jarvis/团队空间/产品设计/移动端/原型截图").frame(width:386,height:32)
        }
        .font(.system(size:13)).foregroundStyle(Color.letters)
        .padding(26).background(Color.ink)
    }
}
#endif
