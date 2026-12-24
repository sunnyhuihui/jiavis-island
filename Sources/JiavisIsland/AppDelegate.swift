import AppKit
import UserNotifications
import CloudKit
import IslandCore

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSMenuDelegate {
    private let model: IslandModel
    private let keys: HotKeys
    private var launcher: Launcher?
    private let home: URL
    private var panel: IslandPanel!
    private var preferences: Preferences!
    private var activity: ActivityMonitor!
    private var replies: PromptServer?
    private var status: NSStatusItem!
    private let menu = NSMenu()

    override init() {
        let library = Library(root: LocalData.root, defaults: Launcher.defaults())
        model = IslandModel(library: library)
        home = FileManager.default.homeDirectoryForCurrentUser
        keys = HotKeys()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSApp.terminate(nil)
            return
        }
        setupEditMenu()
        NotificationCenter.default.addObserver(self,selector:#selector(accountChanged),name:.CKAccountChanged,object:nil)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = MascotArt.menuIcon
        status.button?.toolTip = "jiavis-island"
        status.button?.setAccessibilityLabel("jiavis-island")
        menu.delegate = self
        status.menu = menu
        panel = IslandPanel(model)
        preferences = Preferences(model: model, hotkeys: keys, home: home)
        model.launcherChanged = { [weak self] in self?.configureLauncher($0) }
        configureLauncher(model.launcherEnabled)
        model.openLauncher = { [weak self] in self?.toggleLauncher() }
        model.openSettings = { [weak self] in self?.settings() }
        model.openIntegrations = { [weak self] in
            self?.panel.collapse()
            self?.preferences.show(agents: true)
        }
        model.refresh = { [weak self] in self?.activity.rescan() }
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        activity = ActivityMonitor(home: home, root: model.library.root) { [weak self] values, notices in
            guard let self else { return }
            self.model.update(values, notices: notices)
            self.status.button?.toolTip = "jiavis-island · \(self.model.working) 进行中 · \(self.model.waiting) 待确认"
        }
        preferences.sourcesChanged = { [weak self] sources in
            self?.model.trusted.removeAll()
            self?.model.relay.clear()
            self?.model.closeDetail()
            self?.activity.configure(sources)
        }
        model.inspect = { [weak self] id,limit,tools,receive in self?.activity.inspect(id,limit:limit,includeTools:tools,receive:receive) }
        model.followPhone = { [weak self] id,done in self?.activity.follow(id,receive:done) }
        model.mobileSteps = { [weak self] id,done in self?.activity.mobileSteps(id,receive:done) }
        let server = PromptServer(root:model.library.root,helper:preferences.installer.executable,
            received:{ [weak model] in model?.accept($0) },finished:{ [weak model] in model?.finish($0) })
        replies = server
        model.reply = { [weak server] decision,done in server?.respond(decision,completion:done) }
        model.hookInstalled = { [weak self] in self?.preferences.installer.installed($0) == true }
        model.canSaveRule = { [weak self] in self?.preferences.canAddRule == true }
        model.saveRule = { [weak self] rule in self?.preferences.remember(rule) }
        model.channelAvailable = server.start()
        model.phone.restore()
        activity.start()
        if model.library.hasLoadError { showError(ShortcutError.corruptData) }
        if keys.issue != nil { settings() } else { model.introduce(keys.summary) }
        if CommandLine.arguments.contains("--phone-settings") {
            preferences.show(phone:true)
        }
        if CommandLine.arguments.contains("--finder-settings") { preferences.show(finderPage:true) }
        preferences.updates.checkAtLaunch()
    }

    private func configureLauncher(_ enabled: Bool) {
        guard enabled else {
            keys.stop()
            launcher?.shutdown()
            launcher = nil
            return
        }
        let launcher = Launcher(library: model.library, artwork: model.artwork)
        launcher.styleWindow = { [weak model] in model?.style($0) }
        self.launcher = launcher
        keys.toggle = { [weak self] in self?.toggleLauncher() }
        keys.preview = { [weak self, weak launcher] in
            guard let self, let launcher else { return }
            if self.model.expanded { self.panel.collapse() }
            launcher.show(preview:true)
        }
        keys.endPreview = { [weak launcher] in launcher?.finishPreview(commit:$0) }
        keys.perform = { [weak self, weak launcher] action in
            guard let self, let launcher else { return }
            launcher.perform(action)
            if self.model.expanded { self.panel.collapse() }
        }
        keys.actionsChanged = { [weak launcher] in launcher?.optionActions = $0 }
        launcher.bindingsChanged = { [weak keys] in keys?.updateBindings($0) }
        launcher.onSettings = { [weak self] in self?.settings() }
        keys.start(bindings:Set(launcher.bindings.keys))
        launcher.indexApplications()
    }

    private func setupEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(ActionItem("设置…", key: ",") { [weak self] in self?.settings() })
        appMenu.addItem(ActionItem("退出 jiavis-island", key: "q") { NSApp.terminate(nil) })
        appItem.submenu = appMenu
        let edit = NSMenu(title: "编辑")
        for (label, action, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"),
                                     ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: label, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let entry = NSMenuItem()
        entry.submenu = edit
        main.addItem(entry)
        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "jiavis-island   ·   \(model.working) 进行中", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        if model.launcherEnabled {
            menu.addItem(ActionItem("快速启动    " + keys.summary, symbol: "keyboard") { [weak self] in self?.toggleLauncher() })
        }
        menu.addItem(ActionItem("Agent 会话", symbol: "waveform") { [weak self] in self?.panel.expand(.activity, locked: true) })
        menu.addItem(ActionItem("暂存区    \(model.shelf.count)", symbol: "tray") { [weak self] in self?.panel.expand(.shelf, locked: true) })
        menu.addItem(ActionItem("添加文件…", symbol: "plus") { [weak self] in self?.model.chooseFiles() })
        if model.expanded {
            menu.addItem(ActionItem("收起刘海", symbol: "chevron.up") { [weak self] in self?.panel.collapse() })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("访达+ 设置…", symbol: "folder.badge.gearshape") { [weak self] in
            self?.panel.collapse()
            self?.launcher?.hide()
            self?.preferences.show(finderPage:true)
        })
        menu.addItem(ActionItem("设置…", symbol: "gearshape", key: ",") { [weak self] in self?.settings() })
        menu.addItem(ActionItem("检查更新…", symbol: "arrow.down.circle") { [weak self] in self?.preferences.updates.check() })
        menu.addItem(ActionItem("退出 jiavis-island", symbol: "power", key: "q") { NSApp.terminate(nil) })
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let launcher {
            if !launcher.isVisible { toggleLauncher() }
        } else if !model.expanded && NSApp.keyWindow == nil {
            panel.expand(.activity, locked: true)
        }
        return true
    }

    private func toggleLauncher() {
        guard let launcher else { return }
        panel.collapse()
        launcher.show()
    }

    private func settings() {
        panel.collapse()
        launcher?.hide()
        preferences.show()
    }

    @objc private func accountChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let hub = self?.model.watch, hub.usingCloud else { return }
            hub.disconnect("iCloud 账户有变化，请核对后再连接。")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        preferences?.updates.cancel()
        preferences?.finder.stop()
        model.phone.prepareForQuit()
        model.runs.stopAll()
        model.watch.disconnect()
        replies?.stop()
        activity?.stop()
        configureLauncher(false)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .list])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler handler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["session"] as? String
        DispatchQueue.main.async {
            if let item = self.model.activity.first(where: { $0.id == id }) { self.model.notice(item) }
            else { self.panel.expand(.activity, locked: true) }
            handler()
        }
    }
}
