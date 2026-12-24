import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers
import UserNotifications
import IslandCore

private enum Page: String, CaseIterable {
    case general = "工作台", appearance = "外观与图标", launch = "快速启动", finder = "访达+", agents = "接入 Agent", rules = "自动确认", phone = "iPhone", watch = "Apple Watch", about = "关于与更新"
    var icon: String {
        switch self {
        case .general: return "menubar.rectangle"
        case .launch: return "keyboard"
        case .finder: return "folder.badge.gearshape"
        case .appearance: return "paintpalette"
        case .agents: return "terminal"
        case .rules: return "checkmark.shield"
        case .phone: return "iphone"
        case .watch: return "applewatch"
        case .about: return "info.circle"
        }
    }
}

final class Preferences: NSObject, NSWindowDelegate, ObservableObject {
    let home: URL
    let installer: HookInstaller
    let openCode: OpenCodeInstaller
    @Published var sources: AgentSources
    @Published var openCodeVersion: OpenCodeInstaller.Version?
    var sourcesChanged: (AgentSources) -> Void = { _ in }
    let bridge: Bridge
    let finder: FinderFeature
    let model: IslandModel
    let hotkeys: HotKeys
    private var window: NSWindow?
    private var updateWindow: NSWindow?
    @MainActor lazy var updates: SoftwareUpdate = {
        let updates = SoftwareUpdate(version: version)
        updates.show = { [weak self] manual in self?.showUpdate(manual: manual) }
        updates.close = { [weak self] in self?.updateWindow?.close() }
        return updates
    }()
    @Published fileprivate var page = Page.general
    @Published var policy: ApprovalPolicy
    @Published var login = SMAppService.mainApp.status == .enabled
    @Published var installed: Set<HookInstaller.Client> = []
    @Published var feedback = ""
    var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版" }

    init(model: IslandModel, hotkeys: HotKeys, home: URL) {
        self.home = home
        finder = FinderFeature(root:model.library.root)
        self.sources = .load(root:model.library.root)
        self.model = model
        self.hotkeys = hotkeys
        installer = HookInstaller(home: home, executable: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/jiavis"))
        openCode = OpenCodeInstaller(home:home,
            resources:Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/integrations/opencode"),
            executable:installer.executable)
        bridge = Bridge(root: model.library.root)
        policy = (try? LocalData.read(ApprovalPolicy.self, at: bridge.policy)) ?? ApprovalPolicy()
        super.init()
        finder.openSettings = { [weak self] in self?.show(finderPage:true) }
    }

    #if DEBUG
    func selectFinderPreview() { page = .finder }
    #endif

    func show(agents: Bool = false, phone: Bool = false, finderPage: Bool = false) {
        if finderPage { page = .finder }
        if agents { page = .agents }
        if phone { page = .phone }
        if !FinderFeature.isLab {
            installed = Set(HookInstaller.Client.allCases.filter { installer.installed($0) })
            openCodeVersion = openCode.installed
        }
        if window != nil && page == .finder { finder.refresh(inspectingSettings:true) }
        if window == nil {
            let size = FinderFeature.isLab ? FinderPage.labSize : NSSize(width:750,height:556)
            let win = NSWindow(contentRect: NSRect(origin:.zero,size:size),
                               styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
            win.title = FinderFeature.isLab ? "访达增强 · Jarvis Island 试用版" : "jiavis-island 设置"
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.isReleasedWhenClosed = false
            win.isMovableByWindowBackground = true
            win.contentView = NSHostingView(rootView: PreferencesView(prefs: self, model: model, keys: hotkeys))
            win.center()
            model.style(win)
            win.delegate = self
            window = win
        }
        activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) { hotkeys.cancelRecording() }

    @MainActor private func showUpdate(manual: Bool) {
        if updateWindow == nil {
            let panel = UpdatePanel(updates: updates, book: model.artwork)
            let win = NSWindow(contentViewController: NSHostingController(rootView: panel))
            win.styleMask = [.titled, .closable]
            win.title = "软件更新"
            win.isReleasedWhenClosed = false
            model.style(win)
            win.delegate = self
            win.center()
            updateWindow = win
        }
        if manual {
            activate()
            updateWindow?.makeKeyAndOrderFront(nil)
        } else {
            // Let the user finish typing in their current app.
            updateWindow?.orderFrontRegardless()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === updateWindow {
            updates.cancel()
            updateWindow = nil
        }
    }

    func login(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            login = SMAppService.mainApp.status == .enabled
            if enabled && !login { SMAppService.openSystemSettingsLoginItems() }
        } catch { showError(error) }
    }

    func alerts(_ enabled: Bool) {
        if !enabled { model.systemAlerts = false; return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                self.model.systemAlerts = granted
                if !granted { self.feedback = "未授权系统通知。你仍然可以使用刘海提示。" }
            }
        }
    }

    func toggle(_ client: HookInstaller.Client) {
        let adding = !installed.contains(client)
        let dialog = NSAlert()
        dialog.messageText = adding ? "接入 \(client.title)？" : "移除 \(client.title) 的接入？"
        dialog.informativeText = "将更新 ~/\(client.file)。已有配置会先在同目录备份，其他工具的 Hook 保留。\n\n"
            + (adding ? "客户端将调用应用内的 jiavis 命令上报状态。移动应用后需重新接入。" : "移除后新会话将停止通过此 Hook 上报。")
        let sendsReplies = adding && (client == .codex || client == .claude)
        if sendsReplies {
            dialog.informativeText += "\n同时开启刘海确认与回复。你可在请求出现时选择拒绝、允许或交回客户端。不会自动批准命令。"
        }
        dialog.addButton(withTitle: sendsReplies ? "接入并开启回复" : adding ? "接入" : "移除")
        dialog.addButton(withTitle: "取消")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        do {
            guard !adding || FileManager.default.isExecutableFile(atPath: installer.executable.path)
            else { throw CocoaError(.fileNoSuchFile) }
            let backup = try installer.set(client, enabled: adding)
            installed = Set(HookInstaller.Client.allCases.filter { installer.installed($0) })
            if sendsReplies { model.interactive = true }
            if !adding { model.trusted = model.trusted.filter { $0.value.provider != client.title } }
            feedback = client == .codex && adding ? "请在 Codex 的 /hooks 中审阅并信任本次接入。" : "已更新，重启客户端后生效。"
            if backup != nil { feedback += "原配置已备份为 .bak。" }
        } catch { showError(error) }
    }

    func setPolicy(_ value: ApprovalPolicy) {
        do { try LocalData.save(value, at: bridge.policy); policy = value }
        catch { showError(error) }
    }

    func addRule() {
        let panel = NSOpenPanel()
        panel.title = "选择允许 Claude Code 读取的文档"
        panel.message = "只允许此文件，项目目录默认为它所在的文件夹。"
        panel.allowedContentTypes = ["md", "txt", "rst"].compactMap { UTType(filenameExtension: $0) }
        panel.prompt = "下一步"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let project = NSOpenPanel()
        project.canChooseFiles = false
        project.canChooseDirectories = true
        project.directoryURL = url.deletingLastPathComponent()
        project.message = "选择 Claude Code 的工作目录，必须包含 \(url.lastPathComponent)"
        project.prompt = "加入允许列表"
        guard project.runModal() == .OK, let folder = project.url else { return }
        do {
            let rule = try ReadRule(project: folder, file: url)
            var next = policy
            next.rules.removeAll { $0.id == rule.id }
            next.rules.append(rule)
            setPolicy(next)
        } catch { showError(error) }
    }
}

struct PreferencesView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var model: IslandModel
    @ObservedObject var keys: HotKeys
    var body: some View {
        if FinderFeature.isLab {
            FinderPage(feature:prefs.finder)
        } else {
            settings
        }
    }
    private var settings: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Mascot(book:model.artwork,size:30,active:model.animate && model.working > 0)
                    Text("jiavis-island").font(.system(size: 16, weight: .semibold, design: .rounded))
                }.padding(.leading, 9).padding(.bottom, 23)
                ForEach(Page.allCases, id: \.self) { item in
                    Button {
                        prefs.page = item
                        prefs.feedback = ""
                        keys.cancelRecording()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.icon).frame(width: 19)
                            Text(item.rawValue)
                            Spacer()
                        }.padding(.horizontal, 12).frame(height: 36).contentShape(Rectangle())
                            .foregroundStyle(prefs.page == item ? Color.jade : Color.letters.opacity(0.8))
                            .background(prefs.page == item ? Color.jade.opacity(0.115) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain)
                }
                Spacer()
                Text("v" + prefs.version).font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.muted).padding(12)
            }.padding(.top, 49).padding(.horizontal, 14).padding(.bottom, 10).frame(width: 188)
                .background(Color.adaptive(0xE8EBF3,0x0B0D12))
            VStack(alignment: .leading, spacing: 16) {
                Text(prefs.page.rawValue).font(.system(size: 23, weight: .semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch prefs.page {
                        case .general: general
                        case .launch: launch
                        case .finder: FinderPage(feature:prefs.finder)
                        case .appearance: AppearancePage(model:model,book:model.artwork)
                        case .agents: agents
                        case .rules: rules
                        case .phone: PhonePage(model:model,hub:model.phone,watch:model.watch)
                        case .watch: WatchPage(model:model,hub:model.watch) { prefs.page = .agents }
                        case .about: about
                        }
                        if !prefs.feedback.isEmpty { note(prefs.feedback, tint: .jade) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12)
                }
            }.padding(.top, 43).padding(.horizontal, 26).padding(.bottom, 15)
        }.frame(width: 750, height: 556).background(Color.ink)
            .foregroundStyle(Color.letters).tint(.jade).toggleStyle(.switch).controlSize(.small)
            .font(.system(size: 13))
    }

    private var general: some View {
        Group {
            group {
                HStack {
                    Text("显示位置")
                    Spacer()
                    Picker("", selection: $model.screenChoice) {
                        Text("优先使用内建刘海").tag("auto")
                        Text("主显示器").tag("main")
                        ForEach(NSScreen.screens, id: \.islandID) { screen in
                            Text(screen.localizedName).tag(screen.islandID)
                        }
                    }.labelsHidden().frame(maxWidth: 210)
                }
                row("指针悬停时展开", $model.hover)
                row("显示 Codex 剩余额度", $model.showQuota)
                row("隐藏空闲会话", $model.hideIdle)
                row("隐私模式 · 隐藏标题、项目和对话，暂停回复", $model.hideProjects)
            }
            group {
                row("待确认、完成和错误时展开提示", $model.banners)
                row("系统通知", Binding(get: { model.systemAlerts }, set: prefs.alerts))
                row("播放提示音", $model.sound)
            }
            group { row("登录时启动", Binding(get: { prefs.login }, set: prefs.login)) }
        }
    }

    private var launch: some View {
        Group {
            group {
                row("启用全局启动器", $model.launcherEnabled)
                note(model.launcherEnabled
                     ? "关闭后立即释放所有启动器快捷键，保留当前键位和绑定。"
                     : "开启后可用快捷键打开应用、文件和网页，或查看当前应用的窗口。关闭时不占用 Option 或其他快捷键。")
            }
            if model.launcherEnabled { launchControls }
        }
    }

    private var launchControls: some View {
        Group {
            group {
                HStack {
                    Text("全局启动键")
                    Spacer()
                    Button(keys.recording ? "按下新快捷键 · Esc 取消" : keys.binding.title) { keys.record() }
                        .keyboardShortcut(.defaultAction).controlSize(.regular)
                    Button("还原") { keys.register(.standard) }
                }
                HStack(spacing:5) {
                    ForEach(SoloModifier.allCases, id:\.rawValue) { item in
                        Button {
                            keys.register(Shortcut(code:item.rawValue, modifiers:0))
                        } label: {
                            Text(item.name).font(.system(size:11,weight:.medium))
                                .frame(maxWidth:.infinity).frame(height:29)
                                .foregroundStyle(keys.binding.solo == item ? Color.ink : Color.letters)
                                .background(keys.binding.solo == item ? Color.jade : Color.letters.opacity(0.085),
                                            in:RoundedRectangle(cornerRadius:7))
                        }.buttonStyle(.plain).accessibilityLabel("单按 " + item.name)
                    }
                }
                note(keys.recording ? "按下并松开修饰键，或输入任意键或组合键。Esc 取消。" :
                     keys.binding.solo == .option
                     ? "轻按打开或收起。按住 0.18 秒显示键盘，松开后保持打开。"
                     : "点上方当前键可录制其他按键。单独的修饰键需轻按并松开。")
            }
            if let issue = keys.issue { note(issue, tint:.amber) }
            group {
                row("⌥ + 已绑定键直接打开", $keys.directEnabled)
                note("再次按同一组合键隐藏前台应用，保留窗口。已注册的组合键会优先于其他应用的输入。")
                Divider()
                row("⌥ + ` 显示当前应用的所有窗口", $keys.windowsEnabled)
                note("按住 Option 再按数字 1 左侧的键，无需 Shift。再按一次或按 Esc 返回。")
            }
            if !keys.conflicts.isEmpty {
                note("没有启用的组合键 · " + keys.conflicts.joined(separator:"、") + "。请检查全局启动键或其他应用的快捷键。", tint:.amber)
                Button("重新注册快捷键") { keys.register(keys.binding) }
            }
            if keys.binding.solo != nil && !keys.listening {
                note("系统可能限制全局单键。若没有响应，请允许「输入监控」后重新检测。" +
                     (keys.fallback.map { "也可按 " + $0 + " 唤起。" } ?? ""), tint:.amber)
                HStack {
                    Button("允许输入监控") { keys.requestAccess() }
                    Button("打开系统设置") {
                        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                    }
                    Button("重新检测") { keys.register(keys.binding) }
                }
            }
            if keys.binding.solo == .fn {
                note("请关闭浮引等工具的同键唤起，并将系统「按下 🌐 键时」设为「不执行任何操作」。")
            }
            group {
                Text("按键或点击打开，空格搜索应用和暂存项").fontWeight(.semibold)
                note("点击空键选择应用、文件、文件夹或网页。右键编辑，拖动两个键位可交换绑定。")
                Button("打开启动器") { model.openLauncher() }.controlSize(.regular)
            }
        }
    }

    private var agents: some View {
        AgentConnections(prefs: prefs, model: model, openGuide: openGuide)
    }

    private var rules: some View {
        Group {
            group {
                row("自动确认指定文档的 Read 请求", Binding(get: { prefs.policy.enabled }, set: { value in
                    var next = prefs.policy
                    next.enabled = value
                    prefs.setPolicy(next)
                }))
                note("仅适用于 Claude Code 的 PermissionRequest。工作目录、文件路径和内容必须全部匹配。修改文件后请重新添加。")
            }
            if !prefs.installed.contains(.claude) {
                note("尚未启用 Claude Code Hook。请先前往「接入 Agent」。", tint: .amber)
            }
            HStack {
                Text("允许列表 · \(prefs.policy.rules.count)").fontWeight(.semibold)
                Spacer()
                Button("添加文档…") { prefs.addRule() }
            }
            if !prefs.policy.rules.isEmpty {
                group {
                    ForEach(prefs.policy.rules) { rule in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(rule.file).lineLimit(1).truncationMode(.middle)
                                note(rule.project)
                            }.help(rule.file)
                            Spacer()
                            IconButton("minus.circle", "移除规则") {
                                var next = prefs.policy
                                next.rules.removeAll { $0.id == rule.id }
                                prefs.setPolicy(next)
                            }
                        }
                    }
                }
            }
            note("只可选不超过 2 MB 的 .md、.txt 或 .rst 普通文件。请勿加入敏感文档。命令、写入和其他工具仍由客户端处理。退出工作台后，已接入的 Hook 仍按规则执行。")
        }
    }

    private var about: some View {
        Group {
            group {
                HStack(spacing: 12) {
                    JarvisLogo(book:model.artwork,size:54,active:model.animate)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("jiavis-island").font(.system(size: 19, weight: .semibold, design: .rounded))
                        note("贾维斯刘海工作台 · " + prefs.version + "（" + (Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "开发") + "）")
                    }
                }
                Text("本地运行，无需登录。").fontWeight(.medium)
                note("手机和手表连接需主动开启。手机仅在授权后按需读取对话片段。文件内容和键盘输入不随快捷方式同步。执行结果以客户端为准。")
            }
            group { UpdateSettings(updates: prefs.updates) }
            group {
                Button("打开数据目录") { NSWorkspace.shared.open(model.library.root) }
                Button("打开系统「隐私与安全性」") { FinderFeature.privacy() }
                Button("接入与隐私说明") { openGuide() }
                Button("退出 jiavis-island") { NSApp.terminate(nil) }
            }
            note("卸载前，请先移除接入的 Hook 并关闭登录时启动。")
        }
    }

    private func openGuide() {
        if let url = Bundle.main.url(forResource: "GUIDE", withExtension: "txt") { NSWorkspace.shared.open(url) }
        else { prefs.feedback = "未找到应用内指南，请查看项目 README。" }
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.line))
    }

    private func note(_ value: String, tint: Color = .muted) -> some View {
        Text(value).font(.system(size: 12)).foregroundStyle(tint).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: value).labelsHidden()
        }.frame(minHeight: 21)
    }
}
