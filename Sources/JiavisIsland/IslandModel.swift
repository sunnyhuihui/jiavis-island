import SwiftUI
import AppKit
import IslandCore
import UserNotifications

enum Tab: String, CaseIterable { case activity = "会话", shelf = "暂存区" }

final class IslandModel: ObservableObject {
    let library: Library
    let preview = QuickPreview()
    let relay = TurnRelay()
    lazy var watch = WatchHub(self)
    lazy var phone = PhoneHub(self,defaults:defaults)
    lazy var runs = PhoneRuns(self)
    var followPhone: ((String?,@escaping ([SessionStep]) -> Void) -> Void)?
    var mobileSteps: (String,@escaping ([SessionStep]) -> Void) -> Void = { _,done in done([]) }
    let artwork: Artwork
    // Only Island windows follow the skin. Finder inherits macOS.
    private let themedWindows = NSHashTable<NSWindow>.weakObjects()
    func style(_ window: NSWindow) {
        themedWindows.add(window)
        window.appearance = theme.appearance
    }
    @Published var theme: IslandTheme {
        didSet {
            defaults.set(theme.rawValue,forKey:"theme")
            for window in themedWindows.allObjects { window.appearance = theme.appearance }
        }
    }
    @Published var crownVisibility: CrownVisibility {
        didSet { defaults.set(crownVisibility.rawValue,forKey:"crownVisibility"); resize() }
    }
    @Published var hideIdleIsland: Bool {
        didSet { defaults.set(hideIdleIsland,forKey:"hideIdleIsland"); resize() }
    }
    var showFaces: Bool { crownVisibility.shows(active:activity.contains(where:\.isLive)) }
    var hidePanel: Bool {
        hideIdleIsland && !expanded && toast == nil && introduction == nil && !activity.contains(where:\.isLive)
    }
    @Published var mascotStyle: MascotStyle { didSet { defaults.set(mascotStyle.rawValue,forKey:"mascotStyle") } }
    @Published var animate: Bool { didSet { defaults.set(animate,forKey:"animate") } }
    @Published var showingHistory = false
    @Published var recent: [ShelfReference] = []
    @Published var loadingHistory = false
    var historyGeneration = 0
    private let defaults: UserDefaults
    @Published var launcherEnabled: Bool {
        didSet {
            guard launcherEnabled != oldValue else { return }
            defaults.set(launcherEnabled, forKey: "launcherEnabled")
            if introduction != nil { introduction = nil; resize() }
            launcherChanged(launcherEnabled)
        }
    }
    var launcherChanged: (Bool) -> Void = { _ in }
    private var toastTask: DispatchWorkItem?
    @Published var onlyLive = false
    @Published var introduction: String?
    @Published var expanded = false
    @Published var locked = false
    @Published var top: CGFloat = 32
    @Published var cutout: CGFloat = 190
    @Published var tab: Tab = .activity {
        didSet {
            if tab != .shelf { closeHistory() }
            if tab != .activity { closeDetail() }
        }
    }
    @Published var selected: AgentSession?
    @Published var transcript: [SessionStep] = []
    @Published var detailLimit = 40
    @Published var hasEarlier = false
    @Published var showTools = false
    @Published var reading = false
    @Published var pending: [AgentRequest] = [] {
        didSet {
            if oldValue.isEmpty != pending.isEmpty && (hideIdleIsland || crownVisibility == .active) { resize() }
        }
    }
    @Published var interactive: Bool {
        didSet {
            defaults.set(interactive,forKey:"interactive")
            if !interactive {
                watch.replies = false
                handoffAll()
            }
        }
    }
    @Published var trusted = [String:SessionGrant]()
    var hookInstalled: (HookInstaller.Client) -> Bool = { _ in false }
    var channelAvailable = false
    var availableHeight: CGFloat = 600
    var inspect: (String?,Int,Bool,@escaping ([SessionStep],Bool) -> Void) -> Void = { _,_,_,callback in callback([],false) }
    var reply: (AgentDecision,@escaping (Bool) -> Void) -> Void = { _,callback in callback(false) }
    var saveRule: (ReadRule) -> Void = { _ in }
    var canSaveRule: () -> Bool = { false }
    var ephemeral: [String:[SessionStep]] = [:]
    var detailGeneration = 0
    private var lastPruned = Date()
    @Published var sessions: [AgentSession] = [] {
        didSet {
            if (hideIdleIsland || crownVisibility == .active) &&
                oldValue.contains(where:\.isLive) != sessions.contains(where:\.isLive) { resize() }
        }
    }
    @Published var shelf: [ShelfItem]
    @Published var toast: AgentSession?
    @Published var error: String?
    @Published var banners: Bool { didSet { defaults.set(banners, forKey: "banners") } }
    @Published var sound: Bool { didSet { defaults.set(sound, forKey: "sound") } }
    @Published var hover: Bool { didSet { defaults.set(hover, forKey: "hover") } }
    @Published var hideProjects: Bool {
        didSet {
            defaults.set(hideProjects,forKey:"hideProjects")
            if hideProjects {
                watch.disconnect("隐藏项目时暂停 Apple Watch。")
                handoffAll()
                closeDetail()
                ephemeral.removeAll()
                runs.stopAll()
                relay.clear()
            }
        }
    }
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
        artwork = Artwork(root:library.root)
        theme = defaults.string(forKey:"theme").flatMap(IslandTheme.init(rawValue:)) ?? .system
        crownVisibility = defaults.string(forKey:"crownVisibility").flatMap(CrownVisibility.init(rawValue:)) ?? .always
        hideIdleIsland = defaults.bool(forKey:"hideIdleIsland")
        mascotStyle = defaults.string(forKey:"mascotStyle").flatMap(MascotStyle.init(rawValue:)) ?? .duo
        animate = defaults.object(forKey:"animate") as? Bool ?? true
        self.defaults = defaults
        // Previous versions saved a shortcut on startup. An explicit opt-out always wins.
        launcherEnabled = defaults.object(forKey: "launcherEnabled") as? Bool
            ?? (defaults.bool(forKey: "soloShortcutVersion") || defaults.data(forKey: "shortcut") != nil)
        shelf = library.shelf
        defaults.register(defaults: ["banners":true, "hover":true, "showQuota":true])
        interactive = defaults.bool(forKey:"interactive")
        banners = defaults.bool(forKey: "banners")
        sound = defaults.bool(forKey: "sound")
        hover = defaults.bool(forKey: "hover")
        hideProjects = defaults.bool(forKey: "hideProjects")
        showQuota = defaults.bool(forKey: "showQuota")
        hideIdle = defaults.bool(forKey: "hideIdle")
        systemAlerts = defaults.bool(forKey: "systemAlerts")
        screenChoice = defaults.string(forKey: "screen") ?? "auto"
        preview.styleWindow = { [weak self] in self?.style($0) }
    }

    var activity: [AgentSession] {
        let sessions = runs.overlay(self.sessions)
        guard !pending.isEmpty else { return sessions }
        var ids = Set<String>()
        var priority = [AgentSession]()
        for request in pending where ids.insert(request.session.id).inserted {
            var item = sessions.first(where:{ $0.id == request.session.id }) ?? request.session
            item.state = .waiting
            item.updatedAt = request.session.updatedAt
            item.detail = request.label
            priority.append(item)
        }
        return priority + sessions.filter { !ids.contains($0.id) }
    }
    var visible: [AgentSession] {
        activity.filter { session in
            if onlyLive { return session.state == .working || session.state == .waiting }
            return !(hideIdle && session.state == .idle)
        }
    }
    var working: Int { activity.filter { $0.state == .working }.count }
    var waiting: Int { activity.filter { $0.state == .waiting }.count }
    var quotas: [Quota] {
        guard showQuota else { return [] }
        return sessions.filter { $0.provider == "Codex" && !$0.quota.isEmpty }
            .max(by: { $0.quota[0].sampledAt < $1.quota[0].sampledAt })?.quota ?? []
    }

    var width: CGFloat { expanded && selected != nil ? 548 : expanded || toast != nil || introduction != nil ? 476 : cutout + (showFaces ? 172 : 116) }
    var height: CGFloat { expanded ? min(availableHeight,top + (selected == nil ? 370 : 593)) : (toast == nil && introduction == nil ? top : top + 58) }

    func update(_ values: [AgentSession], notices: [AgentSession]) {
        runs.reconcile(values)
        if values != sessions {
            let previous = sessions
            sessions = values
            if watch.active { watch.reconcile(values) }
            if !relay.drafts.isEmpty || !relay.results.isEmpty { relay.prune(previous:previous,current:activity) }
        }
        let now = Date()
        if now.timeIntervalSince(lastPruned) > 3600 {
            lastPruned = now
            try? library.pruneHistory(now:now)
            if showingHistory { recent.removeAll { now.timeIntervalSince($0.date) >= ShelfReference.lifetime } }
        }
        if !ephemeral.isEmpty {
            ephemeral = ephemeral.filter { now.timeIntervalSince($0.value.last?.date ?? .distantPast) < 86400 }
        }
        if let selected, !activity.contains(where:{ $0.id == selected.id }) { closeDetail() }
        if let toast, toast.state == .waiting, !activity.contains(where:{ $0.id == toast.id && $0.state == .waiting }) {
            self.toast = nil
            resize()
        }
        if !trusted.isEmpty {
            let current = trusted.filter { id,grant in
                activity.contains { $0.id == id && grant.matches($0) }
            }
            if current != trusted { trusted = current }
        }
        notify(notices.filter { item in
            if pending.contains(where:{ $0.session.id == item.id }) || runs.isLocal(item.id) { return false }
            guard item.state == .waiting, item.detail != "需要你回答",
                  let grant = trusted[item.id], grant.matches(item) else { return true }
            // A log entry can beat the Hook to the main queue. Explicit questions
            // and manual prompts bypass this short wait via accept(_:).
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { [weak self] in
                guard let self, !self.pending.contains(where:{ $0.session.id == item.id }),
                      let live = self.sessions.first(where:{ $0.id == item.id }),
                      live.state == .waiting, live.updatedAt == item.updatedAt else { return }
                if let active = self.trusted[item.id], active.token == grant.token,
                   active.lastApproval >= item.updatedAt - 2 { return }
                self.notify([live])
            }
            return false
        })
    }

    func notify(_ notices: [AgentSession]) {
        guard let item = notices.first else { return }
        if watch.active {
            for notice in notices where !pending.contains(where:{ $0.session.id == notice.id }) { watch.notice(notice) }
        }
        if sound { NSSound(named: "Pop")?.play() }
        if banners && !expanded {
            introduction = nil
            toast = item
            resize()
            toastTask?.cancel()
            let task = DispatchWorkItem { [weak self] in self?.toast = nil; self?.resize() }
            toastTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + (item.state == .waiting ? 12 : 4), execute: task)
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
        introduction = launcherEnabled ? shortcut : "查看 Agent 会话"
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
        let google = item.origin == "Antigravity IDE" ? "com.google.antigravity-ide" : "com.google.antigravity"
        if ["WorkBuddy","Antigravity"].contains(item.provider),
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:item.provider == "WorkBuddy" ? "com.tencent.workbuddy.mac" : google) {
            NSWorkspace.shared.openApplication(at:app,configuration:.init()) { [weak self] target, error in
                self?.finishAgentJump(item.provider,opened:target != nil && error == nil)
            }
            return
        }
        guard let path = item.cwd, path.hasPrefix("/") else { report("没有可打开的项目路径"); return }
        let url = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true, values.isPackage != true, NSWorkspace.shared.open(url)
        else { report("没有可打开的项目目录"); return }
        close()
    }

    // Launch Services calls back on its private queue. Both publishing an
    // error and collapsing the AppKit panel belong on the main queue.
    func finishAgentJump(_ provider: String, opened: Bool) {
        DispatchQueue.main.async { [weak self] in
            if opened { self?.close() }
            else { self?.report("无法打开 " + provider) }
        }
    }

    func report(_ text: String) {
        error = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.error == text { self?.error = nil }
        }
    }

    func changeShelf(_ body: () throws -> Void) {
        do {
            try body()
            shelf = library.shelf
            if showingHistory { closeHistory() }
            if library.historyError { report("暂存成功，历史未能更新") }
        }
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
