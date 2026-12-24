import AppKit
import SwiftUI
import IslandCore
import UniformTypeIdentifiers

final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class Launcher: NSObject, ObservableObject, NSWindowDelegate {
    let library: Library
    let artwork: Artwork
    private var panel: LauncherPanel?
    private var monitor: Any?
    private let switcher = ApplicationSwitch()
    private(set) var previewing = false
    private var overviewGeneration = 0
    @Published var optionActions: [UInt16: OptionAction] = [:]
    @Published var windowCount: Int?
    private(set) var frontName = ""
    var bindingsChanged: (Set<UInt16>) -> Void = { _ in }
    weak var searchField: NSTextField?
    weak var pickerField: NSTextField?
    private var hostedSize = NSSize.zero
    @Published private(set) var pickerKey: UInt16?
    @Published private(set) var indexing = false
    private(set) var running = Set<URL>()
    private var runningFirst: [LinkTarget] = []
    #if DEBUG
    // README previews use only curated sample apps. Never inspect the running desktop.
    func previewPicker(_ key: UInt16, applications: [LinkTarget]) {
        pickerKey = key
        running = Set(applications.prefix(3).map(\.location))
        results = applications
    }
    #endif
    private var catalog = ApplicationCatalog()
    var hasInput: Bool { searching || pickerKey != nil }
    private var modal = false
    private var lastIndex = Date.distantPast
    var isVisible: Bool { panel?.isVisible == true }
    var onSettings: () -> Void = {}
    var styleWindow: (NSWindow) -> Void = { _ in }
    @Published var bindings: [UInt16: LinkTarget]
    @Published var editing = false
    @Published var searching = false
    @Published var query = "" { didSet { updateResults() } }
    @Published var results: [LinkTarget] = []
    @Published var selection = 0
    @Published var hovered: UInt16?
    @Published var dropTarget: UInt16?
    static let rowOffsets: [CGFloat] = [0, 0.33, 0.65, 1.13]
    @Published var message = ""
    @Published var gap: CGFloat = 9
    @Published var side: CGFloat = 66

    static func defaults() -> [UInt16: LinkTarget] {
        let paths: [UInt16: String] = [
            18: "/System/Applications/Notes.app", 19: "/System/Applications/Reminders.app",
            20: "/System/Applications/Calendar.app", 21: "/System/Applications/Calculator.app",
            12: "/System/Applications/QuickTime Player.app", 13: "/Applications/Google Chrome.app",
            14: "/System/Applications/Mail.app", 15: "/System/Applications/Music.app",
            0: "/System/Applications/App Store.app", 1: "/Applications/Safari.app",
            2: "/System/Applications/Dictionary.app",
            3: "/System/Library/CoreServices/Finder.app", 17: "/System/Applications/Utilities/Terminal.app",
            9: "/Applications/Visual Studio Code.app", 35: "/System/Applications/Photos.app",
            8: "/Applications/ChatGPT.app"
        ]
        return paths.compactMapValues { try? LinkTarget(file: URL(fileURLWithPath: $0)) }
    }

    init(library: Library, artwork: Artwork? = nil) {
        self.artwork = artwork ?? Artwork(root:library.root)
        self.library = library
        bindings = library.bindings
    }

    func show(preview: Bool = false) {
        guard let screen = NSScreen.atPointer else { return }
        if isVisible {
            if !preview { hide() }
            return
        }
        previewing = preview
        if editing { editing = false }
        if hasInput { stopSearch() }
        if !query.isEmpty { query = "" }
        if !message.isEmpty || library.hasLoadError {
            message = library.hasLoadError ? ShortcutError.corruptData.localizedDescription : ""
        }
        if hovered != nil { hovered = nil }
        if bindings != library.bindings { bindings = library.bindings }
        let available = screen.visibleFrame
        let width = min(1096, available.width - 36)
        let spacing: CGFloat = width >= 960 ? 9 : 6
        if gap != spacing { gap = spacing }
        let keySize = floor(min((width - 56 - gap * 12) / 13.35, (available.height - 245) / 4))
        if side != keySize { side = keySize }
        let size = NSSize(width: width, height: 4 * (side + 8) + 3 * gap + 169)
        if panel == nil {
            let window = LauncherPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isFloatingPanel = true
            window.animationBehavior = .none
            window.becomesKeyOnlyIfNeeded = false
            window.hidesOnDeactivate = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.level = .popUpMenu
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            window.delegate = self
            window.title = "jiavis-island · 快速启动"
            styleWindow(window)
            panel = window
        }
        guard let panel else { return }
        let frame = NSRect(x: round(available.midX - size.width / 2), y: round(available.midY - size.height / 2),
                           width: size.width, height: size.height)
        if hostedSize != size {
            hostedSize = size
            panel.contentView = NSHostingView(rootView: LauncherView(model: self).frame(width: size.width, height: size.height))
        }
        if !panel.frame.equalTo(frame) { panel.setFrame(frame, display:false) }
        updateWindowCount()
        // Keep the foreground app's keyboard focus during an Option hold.
        // Only a solo release should turn the preview into a key window.
        if preview { panel.orderFrontRegardless() }
        else { takeFocus() }
    }

    func finishPreview(commit: Bool) {
        guard previewing else { return }
        previewing = false
        if commit { takeFocus() }
        else { hide() }
    }

    private func takeFocus() {
        guard let panel, monitor == nil else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, !self.modal, self.panel?.isKeyWindow == true else { return event }
            return self.handle(event) ? nil : event
        }
    }

    func hide() {
        if dropTarget != nil { dropTarget = nil }
        previewing = false
        overviewGeneration &+= 1
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if hasInput { stopSearch() }
        panel?.orderOut(nil)
    }

    func shutdown() {
        hide()
        // The hosting view retains its launcher. Release it along with the application index.
        panel?.contentView = nil
        panel = nil
    }

    private func updateWindowCount() {
        overviewGeneration &+= 1
        let generation = overviewGeneration
        windowCount = nil
        frontName = ""
        guard optionActions[Keyboard.grave] == .windows, bindings[Keyboard.grave] == nil,
              let app = NSWorkspace.shared.frontmostApplication else { return }
        frontName = app.localizedName ?? ""
        let pid = app.processIdentifier
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let count = AppWindows.count(for:pid)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.overviewGeneration == generation, self.isVisible else { return }
                self.windowCount = count
            }
        }
    }

    func perform(_ action: OptionAction) {
        switch action {
        case .windows:
            AppWindows.show { [weak self] in
                self?.report("无法显示应用窗口，请试用系统快捷键 ⌃↓。")
            }
            if isVisible { hide() }
        case .target(let code):
            guard let target = library.bindings[code] else { return }
            if target.kind == .application {
                // The nonactivating panel can disappear after the OS has the request.
                // Keep its display and focus work off the path to the target app.
                switcher.toggle(target) { [weak self] in self?.report("无法切换「\(target.title)」，请检查绑定。") }
                if isVisible {
                    let generation = overviewGeneration
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.overviewGeneration == generation else { return }
                        self.hide()
                    }
                }
            } else {
                if isVisible { hide() }
                do { try openTarget(target) }
                catch { report("无法打开「\(target.title)」，请检查绑定。") }
            }
        }
    }

    private func report(_ error: String) {
        if !isVisible { show() }
        overviewGeneration &+= 1
        message = error
    }

    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.modal, !self.editing, self.panel?.isKeyWindow != true else { return }
            self.hide()
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        if hasInput, (event.window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        if event.keyCode == 53 {
            if hasInput { stopSearch() }
            else if editing { editing = false }
            else { hide() }
            return true
        }
        if hasInput {
            switch event.keyCode {
            case 125: selection = min(selection + 1, max(0, results.count - 1))
            case 126: selection = max(0, selection - 1)
            case 36, 76: if results.indices.contains(selection) { select(results[selection]) }
            default: return false
            }
            return true
        }
        if !event.modifierFlags.intersection([.option, .command, .control]).isEmpty { return false }
        if event.isARepeat { return true }
        if event.keyCode == 49 { startSearch(); return true }
        if Keyboard.keys[event.keyCode] != nil { press(event.keyCode); return true }
        return false
    }

    func startSearch() {
        guard !hasInput else { return }
        editing = false
        searching = true
        panel?.makeFirstResponder(searchField)
        query = ""
        indexApplications()
    }

    func stopSearch() {
        panel?.makeFirstResponder(nil)
        searchField?.stringValue = ""
        pickerField?.stringValue = ""
        pickerKey = nil
        searching = false
        query = ""
    }

    func press(_ key: UInt16) {
        if !editing, bindings[key] == nil, optionActions[key] == .windows { perform(.windows) }
        else if let target = bindings[key], !editing { launch(target) }
        else { pickApplication(key) }
    }

    func launch(_ target: LinkTarget) {
        do { try openTarget(target); hide() }
        catch { message = "无法打开「\(target.title)」，请右键重新绑定。" }
    }

    func dropKey(from code: UInt16, point: CGPoint) -> UInt16? {
        guard point.x.isFinite, point.y.isFinite,
              let row = Keyboard.rows.firstIndex(where:{ $0.contains(code) }),
              let col = Keyboard.rows[row].firstIndex(of:code) else { return nil }
        let xUnit = side + gap, yUnit = xUnit + 8
        let x = point.x + (CGFloat(col) + Self.rowOffsets[row]) * xUnit
        let y = point.y + CGFloat(row) * yUnit
        guard y >= -gap/2, y < CGFloat(Keyboard.rows.count)*yUnit-gap/2 else { return nil }
        let line = Int((y+gap/2)/yUnit)
        let position = (x+gap/2)/xUnit - Self.rowOffsets[line]
        guard position >= 0, position < CGFloat(Keyboard.rows[line].count) else { return nil }
        return Keyboard.rows[line][Int(position)]
    }

    func move(from: UInt16, to: UInt16?) {
        dropTarget = nil
        guard let to, from != to, let target = library.bindings[from] else { return }
        bind(target,key:to,from:from)
    }

    func acceptDrop(_ entries: [LinkTarget], at code: UInt16) {
        changeKeys { try library.bindDrop(entries,startingAt:code) }
    }

    func bind(_ target: LinkTarget?, key: UInt16, from: UInt16? = nil) {
        changeKeys { try library.bind(key, target:target, swapFrom:from) }
    }

    private func changeKeys(_ apply: () throws -> Void) {
        do {
            try apply()
            let previous = Set(bindings.keys)
            bindings = library.bindings
            let current = Set(bindings.keys)
            if current != previous { bindingsChanged(current) }
            message = ""
        } catch { message = error.localizedDescription }
    }

    func shelfLabel(_ target: LinkTarget) -> String {
        let duplicate = library.shelf.contains { $0.target.title == target.title && $0.target.location != target.location }
        if !duplicate { return target.title }
        let detail = target.kind == .website ? target.subtitle : target.location.deletingLastPathComponent().lastPathComponent
        return target.title + "  ·  " + detail
    }

    func shelfMenu(for key: UInt16) -> NSMenu {
        let choices = NSMenu()
        for row in library.shelf {
            let item = ActionItem(shelfLabel(row.target), symbol: row.pinned ? "pin.fill" : nil) { [weak self] in
                self?.bind(row.target, key: key)
            }
            item.toolTip = row.target.subtitle
            choices.addItem(item)
        }
        return choices
    }

    func pickApplication(_ key: UInt16) {
        if hasInput { stopSearch() }
        pickerKey = key
        message = ""
        selectedApplications()
        query = ""
        indexApplications()
        focusPicker()
    }

    func focusPicker() {
        guard pickerKey != nil else { return }
        panel?.makeFirstResponder(pickerField)
    }

    func select(_ target: LinkTarget) {
        if let key = pickerKey {
            bind(target,key:key)
            stopSearch()
        } else { launch(target) }
    }

    func choose(_ kind: LinkTarget.Kind, key: UInt16, browse: Bool = false) {
        if kind == .application && !browse {
            pickApplication(key)
            return
        }
        if hasInput { stopSearch() }
        modal = true
        panel?.orderOut(nil)
        defer { modal = false; panel?.makeKeyAndOrderFront(nil) }
        activate()
        if kind == .website {
            let alert = NSAlert()
            alert.messageText = "绑定网页到 " + (Keyboard.keys[key] ?? "")
            alert.informativeText = "可输入域名或完整网址，使用默认浏览器打开。"
            let address = NSTextField(frame: NSRect(x: 0, y: 38, width: 330, height: 26))
            address.placeholderString = "https://example.com"
            let title = NSTextField(frame: NSRect(x: 0, y: 3, width: 330, height: 26))
            title.placeholderString = "显示名称（可选）"
            if let old = bindings[key], old.kind == .website {
                address.stringValue = old.location.absoluteString
                title.stringValue = old.title
            }
            let area = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: 66))
            area.addSubview(address)
            area.addSubview(title)
            address.nextKeyView = title
            alert.accessoryView = area
            alert.window.initialFirstResponder = address
            alert.addButton(withTitle: "保存")
            alert.addButton(withTitle: "取消")
            alert.window.level = NSWindow.Level(rawValue:NSWindow.Level.popUpMenu.rawValue + 1)
            while alert.runModal() == .alertFirstButtonReturn {
                do {
                    bind(try LinkTarget(website: address.stringValue, title: title.stringValue), key: key)
                    break
                } catch { alert.informativeText = error.localizedDescription }
            }
        } else {
            let picker = NSOpenPanel()
            picker.title = "选择" + kind.rawValue
            picker.prompt = "绑定"
            picker.canChooseFiles = kind != .folder
            picker.canChooseDirectories = kind == .folder
            picker.level = NSWindow.Level(rawValue:NSWindow.Level.popUpMenu.rawValue + 1)
            if kind == .application {
                picker.allowedContentTypes = [.applicationBundle]
                picker.directoryURL = URL(fileURLWithPath: "/Applications")
            }
            guard picker.runModal() == .OK, let url = picker.url else { return }
            do { bind(try LinkTarget(file: url), key: key) } catch { message = error.localizedDescription }
        }
    }

    func indexApplications(force: Bool = false) {
        guard !indexing && (force || Date().timeIntervalSince(lastIndex) > 120) else { return }
        indexing = true
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = ApplicationCatalog.scan()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.catalog = result
                self.lastIndex = Date()
                self.indexing = false
                if self.pickerKey != nil { self.selectedApplications() }
                if self.hasInput { self.updateResults() }
            }
        }
    }

    private func selectedApplications() {
        let workspace = NSWorkspace.shared
        let front = workspace.frontmostApplication?.bundleURL
        let active = workspace.runningApplications.compactMap { app -> URL? in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  let url = app.bundleURL, url.pathExtension == "app",
                  !["jiavis-island.app", "Jarvis Island.app"].contains(url.lastPathComponent) else { return nil }
            return url.standardizedFileURL
        }
        running = Set(active)
        let known = Dictionary(catalog.targets.map { ($0.location,$0) },uniquingKeysWith:{ a,_ in a })
        runningFirst = running.compactMap { known[$0] ?? (try? LinkTarget(file:$0)) }.sorted {
            if $0.location == front || $1.location == front { return $1.location != front }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    private func updateResults() {
        if selection != 0 { selection = 0 }
        guard hasInput || !query.isEmpty else {
            if !results.isEmpty { results = [] }
            return
        }
        let first = pickerKey != nil ? runningFirst :
            bindings.sorted(by:{ $0.key < $1.key }).map(\.value) + library.shelf.map(\.target)
        results = catalog.search(query, first:first)
    }
}
