import SwiftUI
import AppKit
import IslandCore
import UserNotifications

enum Tab: String, CaseIterable { case activity = "会话", shelf = "暂存区" }

final class IslandModel: ObservableObject {
    let library: Library
    let preview = QuickPreview()
    private let defaults: UserDefaults
    private var toastTask: DispatchWorkItem?
    @Published var onlyLive = false
    @Published var introduction: String?
    @Published var expanded = false
    @Published var locked = false
    @Published var top: CGFloat = 32
    @Published var cutout: CGFloat = 190
    @Published var tab: Tab = .activity
    @Published var sessions: [AgentSession] = []
    @Published var shelf: [ShelfItem]
    @Published var toast: AgentSession?
    @Published var error: String?
    @Published var banners: Bool { didSet { defaults.set(banners, forKey: "banners") } }
    @Published var sound: Bool { didSet { defaults.set(sound, forKey: "sound") } }
    @Published var hover: Bool { didSet { defaults.set(hover, forKey: "hover") } }
    @Published var hideProjects: Bool { didSet { defaults.set(hideProjects, forKey: "hideProjects") } }
    @Published var showQuota: Bool { didSet { defaults.set(showQuota, forKey: "showQuota") } }
    @Published var hideIdle: Bool { didSet { defaults.set(hideIdle, forKey: "hideIdle") } }
    @Published var screenChoice: String { didSet { defaults.set(screenChoice, forKey: "screen"); resize() } }
    @Published var systemAlerts: Bool { didSet { defaults.set(systemAlerts, forKey: "systemAlerts") } }
    var resize: () -> Void = {}
    var show: (Tab, Bool) -> Void = { _,_ in }
    var close: () -> Void = {}
    var openLauncher: () -> Void = {}
    var openSettings: () -> Void = {}
    var openIntegrations: () -> Void = {}
    var refresh: () -> Void = {}
    var busy = false

    init(library: Library, defaults: UserDefaults = .standard) {
        self.library = library
        self.defaults = defaults
        shelf = library.shelf
        defaults.register(defaults: ["banners":true, "hover":true, "showQuota":true])
        banners = defaults.bool(forKey: "banners")
        sound = defaults.bool(forKey: "sound")
        hover = defaults.bool(forKey: "hover")
        hideProjects = defaults.bool(forKey: "hideProjects")
        showQuota = defaults.bool(forKey: "showQuota")
        hideIdle = defaults.bool(forKey: "hideIdle")
        systemAlerts = defaults.bool(forKey: "systemAlerts")
        screenChoice = defaults.string(forKey: "screen") ?? "auto"
    }

    var visible: [AgentSession] {
        sessions.filter { session in
            if onlyLive { return session.state == .working || session.state == .waiting }
            return !(hideIdle && session.state == .idle)
        }
    }
    var working: Int { sessions.filter { $0.state == .working }.count }
    var waiting: Int { sessions.filter { $0.state == .waiting }.count }
    var quotas: [Quota] {
        guard showQuota else { return [] }
        return sessions.filter { $0.provider == "Codex" && !$0.quota.isEmpty }
            .max(by: { $0.quota[0].sampledAt < $1.quota[0].sampledAt })?.quota ?? []
    }

    var width: CGFloat { expanded || toast != nil || introduction != nil ? 448 : cutout + 110 }
    var height: CGFloat { expanded ? top + 355 : (toast == nil && introduction == nil ? top : top + 58) }

    func update(_ values: [AgentSession], notices: [AgentSession]) {
        if values != sessions { sessions = values }
        guard let item = notices.first else { return }
        if sound { NSSound(named: "Pop")?.play() }
        if banners && !expanded {
            introduction = nil
            toast = item
            resize()
            toastTask?.cancel()
            let task = DispatchWorkItem { [weak self] in self?.toast = nil; self?.resize() }
            toastTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: task)
        }
        if systemAlerts {
            for event in notices.prefix(5) {
                let content = UNMutableNotificationContent()
                content.title = event.provider + " · " + event.state.label
                content.body = hideProjects ? event.detail : event.project + " · " + event.detail
                content.userInfo = ["session":event.id]
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString,
                    content: content, trigger: nil), withCompletionHandler: nil)
            }
        }
    }

    func introduce(_ shortcut: String) {
        guard !defaults.bool(forKey: "introduced") else { return }
        defaults.set(true, forKey: "introduced")
        introduction = shortcut
        resize()
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
            guard let self, self.introduction != nil else { return }
            self.introduction = nil
            self.resize()
        }
    }

    func jump(_ item: AgentSession) {
        if item.provider == "Codex", item.id.hasPrefix("codex:"),
           let id = UUID(uuidString: String(item.id.dropFirst(6))),
           let url = URL(string: "codex://threads/" + id.uuidString.lowercased()),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil, NSWorkspace.shared.open(url) {
            close()
            return
        }
        guard let path = item.cwd, path.hasPrefix("/") else { report("没有可打开的项目路径"); return }
        let url = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true, values.isPackage != true, NSWorkspace.shared.open(url)
        else { report("没有可打开的项目目录"); return }
        close()
    }

    func report(_ text: String) {
        error = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.error == text { self?.error = nil }
        }
    }

    func changeShelf(_ body: () throws -> Void) {
        do { try body(); shelf = library.shelf }
        catch { report(error.localizedDescription) }
    }

    func remove(_ item: ShelfItem) {
        changeShelf { try library.update(shelf.filter { $0.id != item.id }) }
    }

    func pin(_ item: ShelfItem) {
        var next = shelf
        guard let idx = next.firstIndex(where: { $0.id == item.id }) else { return }
        next[idx].pinned.toggle()
        changeShelf { try library.update(next) }
    }

    func add(_ target: LinkTarget) {
        show(.shelf, true)
        changeShelf { try library.add([target]) }
    }

    func chooseFiles() {
        busy = true
        defer { busy = false }
        activate()
        let dialog = NSOpenPanel()
        dialog.allowsMultipleSelection = true
        dialog.canChooseDirectories = true
        dialog.title = "添加到暂存区"
        dialog.prompt = "暂存"
        if dialog.runModal() == .OK {
            show(.shelf, true)
            changeShelf { try library.add(dialog.urls.map { try LinkTarget(file: $0) }) }
        }
    }

    func pasteFiles() {
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
              !urls.isEmpty else { report("剪贴板中没有文件或网址"); return }
        changeShelf {
            try library.add(urls.map { try $0.isFileURL ? LinkTarget(file: $0) : LinkTarget(website: $0.absoluteString) })
        }
    }
}
