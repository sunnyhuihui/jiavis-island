import AppKit
import Carbon
import IslandCore
import SwiftUI

struct Shortcut: Codable, Equatable {
    let code: UInt16
    let modifiers: UInt
    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    static let standard = Shortcut(code: SoloModifier.option.rawValue, modifiers:0)
    static let fallback = Shortcut(code: 38, modifiers: NSEvent.ModifierFlags.option.rawValue)

    static func option(_ code: UInt16) -> Shortcut {
        Shortcut(code:code, modifiers:NSEvent.ModifierFlags.option.rawValue)
    }

    var identifier: UInt32 { UInt32(code) | (carbon << 16) }
    var solo: SoloModifier? { modifiers == 0 ? SoloModifier(keyCode:code) : nil }

    var carbon: UInt32 {
        var value: UInt32 = 0
        if flags.contains(.command) { value |= UInt32(cmdKey) }
        if flags.contains(.option) { value |= UInt32(optionKey) }
        if flags.contains(.control) { value |= UInt32(controlKey) }
        if flags.contains(.shift) { value |= UInt32(shiftKey) }
        return value
    }

    var title: String {
        if let solo { return solo.name }
        var prefix = ""
        if flags.contains(.control) { prefix += "⌃" }
        if flags.contains(.option) { prefix += "⌥" }
        if flags.contains(.shift) { prefix += "⇧" }
        if flags.contains(.command) { prefix += "⌘" }
        return prefix + (Keyboard.keys[code] ?? Keyboard.extra[code] ?? "Key \(code)")
    }
}

private extension SoloModifier {
    var flag: NSEvent.ModifierFlags {
        switch self {
        case .option: return .option
        case .control: return .control
        case .command: return .command
        case .shift: return .shift
        case .fn: return .function
        }
    }
}

final class HotKeys: ObservableObject {
    private let global = GlobalHotKeys()
    private(set) var isRunning = false
    private var carbonKey: Shortcut?
    private var holdTask: DispatchWorkItem?
    private var boundCodes = Set<UInt16>()
    private(set) var actions: [UInt16: OptionAction] = [:]
    @Published private(set) var conflicts: [String] = []
    @Published var directEnabled: Bool {
        didSet { settings.set(directEnabled,forKey:"optionDirect"); syncKeys() }
    }
    @Published var windowsEnabled: Bool {
        didSet { settings.set(windowsEnabled,forKey:"optionWindows"); syncKeys() }
    }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var detector = ModifierTap()
    private var recorderDetector = ModifierTap()
    private let settings: UserDefaults
    @Published private(set) var binding: Shortcut
    @Published private(set) var listening = false
    @Published var issue: String?
    @Published var recording = false
    private var recorder: Any?
    private var local: Any?
    private var flagsMonitor: Any?
    var isRegistered: Bool { carbonKey.map(global.contains) ?? false }
    var fallback: String? { binding.solo == nil ? nil : carbonKey?.title }
    var summary: String { binding.title + (fallback.map { " / " + $0 } ?? "") }
    var toggle: () -> Void = {}
    var preview: () -> Void = {}
    var endPreview: (Bool) -> Void = { _ in }
    var perform: (OptionAction) -> Void = { _ in }
    var actionsChanged: ([UInt16: OptionAction]) -> Void = { _ in }

    init(settings: UserDefaults = .standard) {
        self.settings = settings
        let saved = settings.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from:$0) }
        // Migrate the old default once. Explicitly recorded shortcuts survive upgrades.
        let migrate = !settings.bool(forKey:"soloShortcutVersion") && saved == .fallback
        let initial: Shortcut = migrate ? .standard : saved ?? .standard
        binding = initial
        let defaultOption = initial.solo == .option
        directEnabled = settings.object(forKey:"optionDirect") as? Bool ?? defaultOption
        windowsEnabled = settings.object(forKey:"optionWindows") as? Bool ?? defaultOption
    }

    private func trigger(_ shortcut: Shortcut) {
        cancelGesture()
        guard isRunning, !recording, NSApp.modalWindow == nil else { return }
        if shortcut == carbonKey { toggle() }
        else if shortcut == .option(shortcut.code), let action = actions[shortcut.code] { perform(action) }
    }

    func start(bindings: Set<UInt16> = []) {
        guard !isRunning else { return }
        isRunning = true
        boundCodes = bindings
        global.perform = { [weak self] in self?.trigger($0) }
        global.start()
        local = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.flagsChanged,.leftMouseDown,.rightMouseDown,.scrollWheel]) {
            [weak self] event in
            guard let self, self.isRunning, !self.recording else { return event }
            if !self.listening {
                if event.type == .flagsChanged { self.handleFlags(event) }
                else if self.binding.solo != nil { self.cancelGesture() }
            }
            guard event.type == .keyDown, NSApp.modalWindow == nil else { return event }
            let flags = event.modifierFlags.intersection([.command,.control,.option,.shift])
            let key = Shortcut(code:event.keyCode, modifiers:flags.rawValue)
            guard self.global.contains(key) else { return event }
            if !event.isARepeat { self.trigger(key) }
            return nil
        }
        register(binding)
    }

    func updateBindings(_ codes: Set<UInt16>) {
        boundCodes = codes
        syncKeys()
    }

    /// Reconcile only on settings and binding changes, never on individual keystrokes.
    private func syncKeys() {
        guard isRunning, !recording else { return }
        var map = OptionAction.map(boundCodes, direct:directEnabled, windows:windowsEnabled)
        var main: Shortcut? = binding.solo == nil ? binding : nil
        if binding.solo != nil, !listening {
            main = map[Shortcut.fallback.code] == nil ? .fallback :
                Shortcut(code:Shortcut.fallback.code,modifiers:NSEvent.ModifierFlags([.control,.option]).rawValue)
        }
        var keep = Set<UInt32>()
        var failed = [String]()
        carbonKey = nil
        if let main {
            if global.install(main) {
                carbonKey = main
                keep.insert(main.identifier)
            } else { failed.append(main.title) }
        }
        for code in map.keys.sorted() {
            let shortcut = Shortcut.option(code)
            if shortcut != main && global.install(shortcut) {
                keep.insert(shortcut.identifier)
            } else {
                failed.append(shortcut.title)
                map[code] = nil
            }
        }
        global.retain(keep)
        conflicts = failed
        if actions != map { actions = map; actionsChanged(map) }
    }

    func register(_ value: Shortcut) {
        guard isRunning else { return }
        cancelRecording()
        issue = nil
        if value.solo == nil && !global.install(value) {
            issue = "无法注册 \(value.title)，可能已被系统或其他应用占用。请换一个键。"
            return
        }
        stopModifier()
        binding = value
        if value.solo != nil { listen() }
        else {
            flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching:.flagsChanged) { [weak self] in
                self?.global.modifiersChanged($0.modifierFlags)
            }
        }
        syncKeys()
        settings.set(try? JSONEncoder().encode(value),forKey:"shortcut")
        settings.set(true,forKey:"soloShortcutVersion")
    }

    func record() {
        guard isRunning else { return }
        if recording { cancelRecording(); return }
        recording = true
        cancelGesture()
        global.retain([])
        recorder = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.flagsChanged,.leftMouseDown,.rightMouseDown]) {
            [weak self] event in
            guard let self else { return event }
            if event.type == .flagsChanged {
                if let picked = Self.detect(event, using:&self.recorderDetector) {
                    self.register(Shortcut(code:picked.rawValue,modifiers:0))
                }
                return event
            }
            guard event.type == .keyDown else { self.recorderDetector.cancel(); return event }
            self.cancelRecording()
            if event.keyCode == 53 { return nil }
            let flags = event.modifierFlags.intersection([.command,.control,.option,.shift])
            let value = Shortcut(code:event.keyCode,modifiers:flags.rawValue)
            if flags.intersection([.command,.control,.option]).isEmpty && !(Keyboard.extra[event.keyCode]?.hasPrefix("F") ?? false) {
                let alert = NSAlert()
                alert.messageText = "将 \(value.title) 设为全局启动键？"
                alert.informativeText = "此键将优先唤起启动器，可能影响其他应用中的输入。建议使用单按修饰键或组合键。"
                alert.addButton(withTitle:"取消")
                alert.addButton(withTitle:"仍然使用")
                guard alert.runModal() == .alertSecondButtonReturn else { return nil }
            }
            self.register(value)
            return nil
        }
    }

    func cancelRecording() {
        if let recorder { NSEvent.removeMonitor(recorder); self.recorder = nil }
        let restore = recording
        recording = false
        recorderDetector.cancel()
        cancelGesture()
        if restore { syncKeys() }
    }

    // Aggregate counters catch shortcuts and mouse chords even if AppKit does not
    // deliver the intervening key. No printable key data is requested or retained.
    private static func detect(_ event: NSEvent, using recognizer: inout ModifierTap) -> SoloModifier? {
        guard let modifier = SoloModifier(keyCode:event.keyCode) else { recognizer.cancel(); return nil }
        let flags = event.modifierFlags.intersection([.command,.option,.control,.shift,.function])
        return recognizer.handle(code:event.keyCode,down:flags.contains(modifier.flag),
                                 mixed:!flags.subtracting(modifier.flag).isEmpty || NSEvent.pressedMouseButtons != 0,
                                 time:event.timestamp,activity:activityCount())
    }

    private static func activityCount() -> UInt32 {
        [CGEventType.keyDown,.keyUp,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel]
            .reduce(UInt32(0)) { $0 &+ CGEventSource.counterForEventType(.combinedSessionState,eventType:$1) }
    }

    private func cancelGesture() {
        holdTask?.cancel()
        holdTask = nil
        let dismiss = detector.isHolding
        detector.cancel()
        // Never spend time taking down a panel inside a listen-only event tap.
        if dismiss { DispatchQueue.main.async { [weak self] in self?.endPreview(false) } }
    }

    private func handleFlags(_ event: NSEvent) {
        guard isRunning else { return }
        global.modifiersChanged(event.modifierFlags)
        guard !recording, let selected = binding.solo, NSApp.modalWindow == nil else { cancelGesture(); return }
        holdTask?.cancel()
        holdTask = nil
        let held = detector.isHolding
        let released = Self.detect(event, using:&detector)
        if held { endPreview(released == selected); return }
        if released == selected {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning else { return }
                self.toggle()
            }
            return
        }
        guard selected == .option, detector.pendingOption else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.holdTask = nil
            let flags = NSEvent.modifierFlags.intersection([.command,.option,.control,.shift,.function])
            guard flags == .option, NSEvent.pressedMouseButtons == 0, NSApp.modalWindow == nil,
                  self.detector.beginHold(time:ProcessInfo.processInfo.systemUptime,activity:Self.activityCount()) else { return }
            self.preview()
        }
        holdTask = task
        DispatchQueue.main.asyncAfter(deadline:.now() + ModifierTap.holdDelay, execute:task)
    }

    func requestAccess() {
        guard isRunning else { return }
        if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        register(binding)
    }

    private func listen() {
        if CGPreflightListenEventAccess() {
            let mask = [CGEventType.flagsChanged,.keyDown,.keyUp,.leftMouseDown,.otherMouseDown,.rightMouseDown,.scrollWheel]
                .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
            tap = CGEvent.tapCreate(tap:.cgSessionEventTap, place:.tailAppendEventTap, options:.listenOnly,
                                    eventsOfInterest:mask, callback:{ _,type,event,context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
                if type == .flagsChanged, let change = NSEvent(cgEvent:event) {
                    owner.handleFlags(change)
                } else {
                    if type == .keyUp {
                        owner.global.released(UInt16(truncatingIfNeeded:event.getIntegerValueField(.keyboardEventKeycode)))
                    }
                    owner.cancelGesture()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput, let port = owner.tap {
                        CGEvent.tapEnable(tap:port,enable:true)
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo:Unmanaged.passUnretained(self).toOpaque())
            if let tap {
                source = CFMachPortCreateRunLoopSource(nil,tap,0)
                CFRunLoopAddSource(CFRunLoopGetMain(),source,.commonModes)
                CGEvent.tapEnable(tap:tap,enable:true)
                listening = CGEvent.tapIsEnabled(tap:tap)
                if listening { return }
                stopModifier()
            }
        }
        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching:.flagsChanged) { [weak self] in self?.handleFlags($0) }
    }

    private func stopModifier() {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor); self.flagsMonitor = nil }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        cancelGesture()
        listening = false
    }

    func stop() {
        guard isRunning else { return }
        // Cancelling a recording normally restores hotkeys. Do not re-register during shutdown.
        isRunning = false
        cancelRecording()
        stopModifier()
        if let local { NSEvent.removeMonitor(local); self.local = nil }
        global.stop()
        carbonKey = nil
        conflicts = []
        issue = nil
        actions = [:]
        actionsChanged(actions)
    }
}
