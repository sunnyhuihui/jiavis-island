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
    private let roots: [URL]
    private let capturing = FinderFeature.isLab && CommandLine.arguments.contains("--capture")
    static var isLab: Bool { Bundle.main.object(forInfoDictionaryKey:"JarvisFinderLab") as? Bool == true }
    static var packaged: Bool { Bundle.main.object(forInfoDictionaryKey:"JarvisFinderGroup") != nil }

    init(root: URL) {
        file = root.appendingPathComponent("Finder.json")
        // Even on a fully authorised Mac, UI tests must not change Finder's
        // registered folders or take ownership of the user's live menu port.
        channel = capturing ? FinderChannel(root:root,prefix:"app.jiavis.fixture." + UUID().uuidString) : FinderChannel.shared()
        roots = [FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL]
        address.notice = { [weak self] text in if self?.addressNote != text { self?.addressNote = text } }
        do {
            let initial = try FinderOptions.load(file)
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
        if let channel {
            do {
                try channel.publish(menu) { [weak self] click in self?.create(click) }
                ready = true
            } catch {
                ready = false
                note = "扩展通信不可用，请检查主程序与扩展的签名和共享容器。"
            }
        } else { note = "未配置扩展共享容器。地址栏可单独使用。" }
        guard options.enabled else { return }
        if active == nil {
            active = NotificationCenter.default.addObserver(forName:NSApplication.didBecomeActiveNotification,
                                                           object:nil,queue:.main) { [weak self] _ in self?.refresh() }
        }
        refresh()
    }

    func refresh(inspectingSettings: Bool = false) {
        accessibility = AXIsProcessTrusted()
        menuEnabled = Self.packaged && FIFinderSyncController.isExtensionEnabled
        // Inspecting the settings page is also useful when the feature is off.
        // A read-only permission query never starts window observation.
        if options.enabled { address.apply(!capturing && options.showsAddress && accessibility) }
        if !options.showsAddress { addressNote = "" }
        if options.showsAddress || inspectingSettings { automationStatus(ask:false) }
    }

    func requestAccessibility() {
        if !AXIsProcessTrusted() {
            // Request only in direct response to the settings button.
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt:true] as CFDictionary)
        }
    }
    func requestAutomation() {
        if automation == -1743 {
            NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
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

    private func create(_ request: FinderRequest) {
        // A Finder background menu can be used while another application
        // remains active. Its validated container, not focus, owns the action.
        guard options.offersFiles, ready,
              let resources = Bundle.main.resourceURL?.appendingPathComponent("FinderTemplates") else { return }
        do {
            let made = try FinderCreate.create(request.id,in:request.folder,roots:roots,options:options,resources:resources)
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
