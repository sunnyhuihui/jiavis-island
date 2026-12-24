import AppKit
import FinderSync
import IslandCore
import Combine

final class FinderFeature: ObservableObject {
    @Published private(set) var options = FinderOptions()
    @Published private(set) var accessibility = false
    @Published private(set) var automation: OSStatus?
    @Published private(set) var menuEnabled = false
    @Published private(set) var ready = false
    @Published private(set) var note = ""
    @Published private(set) var addressNote = ""
    @Published private(set) var canSave = true
    private let file: URL
    private let address = FinderFollower()
    private lazy var helper = FinderPermissionPanel()
    func showPermissions() { helper.show(for:self) }
    var openSettings: () -> Void {
        get { address.openSettings }
        set { address.openSettings = newValue }
    }
    #if DEBUG
    var visibleBar: FinderBar? { address.visibleBar }
    #endif
    private let channel: FinderChannel?
    private var active: NSObjectProtocol?
    private var statusVersion = 0
    private var menuID: UUID?
    private let roots: [URL]
    private let capturing: Bool
    static var isLab: Bool { Bundle.main.object(forInfoDictionaryKey:"JarvisFinderLab") as? Bool == true }
    static let hasExtension = Bundle.main.object(forInfoDictionaryKey:"JarvisFinderGroup") != nil
        && Bundle.main.builtInPlugInsURL.map { FileManager.default.fileExists(atPath:$0.appendingPathComponent("JarvisFinder.appex").path) } == true

    init(root: URL) {
        file = root.appendingPathComponent("Finder.json")
        capturing = Self.isLab ? CommandLine.arguments.contains("--capture") : root != LocalData.root
        // Even on a fully authorised Mac, UI tests must not change Finder's
        // registered folders or take ownership of the user's live menu port.
        channel = capturing ? FinderChannel(root:root,prefix:"app.jiavis.fixture." + UUID().uuidString)
                            : (Self.hasExtension ? FinderChannel.shared() : nil)
        roots = [FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL]
        address.notice = { [weak self] text in if self?.addressNote != text { self?.addressNote = text } }
        do {
            let preview = root.deletingLastPathComponent().appendingPathComponent("Jarvis Finder Lab/Finder.json")
            let initial = try FinderOptions.load(file,preview:!Self.isLab && !capturing ? preview : nil)
            if !FileManager.default.fileExists(atPath:file.path) { try LocalData.save(initial,at:file) }
            options = initial
        } catch {
            canSave = false
            options.enabled = false
            note = "无法读取访达偏好。已停止增强，保留原文件。"
        }
        apply()
    }

    func change(_ body: (inout FinderOptions) -> Void) {
        guard canSave else { return }
        var candidate = options
        body(&candidate)
        guard candidate.valid, candidate != options else { return }
        do {
            try LocalData.save(candidate,at:file)
            options = candidate
            note = ""
            apply()
        } catch {
            // A storage error must never keep a feature the user just stopped running.
            if (options.enabled && !candidate.enabled) || (options.address && !candidate.address)
                || (options.newFile && !candidate.newFile) {
                options = candidate
                apply()
                note = "已暂停所选功能，但未能写入设置。重启后请重新检查。"
            } else { note = "设置未能保存，已保留原选择。" }
        }
    }

    func stop() {
        statusVersion &+= 1
        menuID = nil
        address.newFiles = nil
        address.apply(false)
        addressNote = ""
        if let active { NotificationCenter.default.removeObserver(active) }
        active = nil
        channel?.invalidate()
        ready = false
    }

    private func apply() {
        if !options.enabled { stop() }
        let menu = FinderMenu(options,roots:roots)
        menuID = menu.epoch
        address.newFiles = nil
        if options.showsAddress && options.offersFiles && !Self.isLab {
            address.newFiles = { [weak self] folder in
                guard FinderCreate.allows(folder,under:menu.roots) else { return nil }
                let items = NSMenu(title:"新建文件")
                for entry in menu.entries {
                    items.addItem(ActionItem(entry.title + "  ·  ." + entry.suffix) { [weak self] in
                        guard self?.menuID == menu.epoch else { return }
                        self?.address.confirm(folder) { [weak self] in
                            self?.create(entry.id,in:folder)
                        }
                    })
                }
                return items
            }
        }
        if let channel {
            do {
                try channel.publish(menu) { [weak self] click in
                    guard let self, self.ready else { return }
                    self.create(click.id,in:click.folder)
                }
                ready = options.offersFiles
            } catch {
                ready = false
                note = "扩展通信不可用，请检查主程序与扩展的签名和共享容器。"
            }
        } else if Self.hasExtension { note = "扩展共享容器不可用。可以从地址栏新建文件。" }
        guard options.enabled else { return }
        if active == nil {
            active = NotificationCenter.default.addObserver(forName:NSApplication.didBecomeActiveNotification,
                                                           object:nil,queue:.main) { [weak self] _ in self?.refresh() }
        }
        refresh()
    }

    func refresh(inspectingSettings: Bool = false) {
        accessibility = AXIsProcessTrusted()
        menuEnabled = Self.hasExtension && FIFinderSyncController.isExtensionEnabled
        // Inspecting the settings page is also useful when the feature is off.
        // A read-only permission query never starts window observation.
        if options.enabled { address.apply(!capturing && options.showsAddress && accessibility) }
        if !options.showsAddress { addressNote = "" }
        if options.showsAddress || inspectingSettings { automationStatus(ask:false) }
    }

    static func privacy(_ item: String? = nil) {
        let dest = "x-apple.systempreferences:com.apple.preference.security" + (item.map { "?" + $0 } ?? "")
        if !NSWorkspace.shared.open(URL(string:dest)!) {
            NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/System Settings.app"))
        }
    }
    func requestAccessibility() { Self.privacy("Privacy_Accessibility") }
    func requestAutomation() {
        if automation == -1743 {
            Self.privacy("Privacy_Automation")
        } else { automationStatus(ask:true) }
    }
    func manageMenu() { FIFinderSyncController.showExtensionManagementInterface() }

    private func automationStatus(ask: Bool) {
        statusVersion &+= 1
        let version = statusVersion
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let value = FinderNavigation.permission(ask:ask)
            DispatchQueue.main.async { [weak self] in
                guard let self, version == self.statusVersion else { return }
                self.automation = value
                self.address.automation = self.options.showsAddress && value == noErr
            }
        }
    }

    private func create(_ id: String, in folder: URL) {
        guard options.offersFiles,
              let resources = Bundle.main.resourceURL?.appendingPathComponent("FinderTemplates") else { return }
        do {
            let made = try FinderCreate.create(id,in:folder,roots:roots,options:options,resources:resources)
            NSWorkspace.shared.activateFileViewerSelecting([made])
            note = "已新建「" + made.lastPathComponent + "」，可在访达中按回车重命名。"
        } catch {
            note = error.localizedDescription
            let alert = NSAlert()
            alert.messageText = "无法在这个位置新建文件"
            alert.informativeText = note
            alert.runModal()
        }
    }
}
