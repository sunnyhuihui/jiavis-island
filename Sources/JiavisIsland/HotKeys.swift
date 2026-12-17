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
    private var registered: EventHotKeyRef?
    private var carbonKey: Shortcut?
    private var handler: EventHandlerRef?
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
    private var lastPress: TimeInterval = 0
    var isRegistered: Bool { registered != nil && handler != nil }
    var fallbackActive: Bool { binding.solo != nil && carbonKey == .fallback }
    var summary: String { binding.title + (fallbackActive ? " / ⌥J" : "") }
    var toggle: () -> Void = {}

    init(settings: UserDefaults = .standard) {
        self.settings = settings
        let saved = settings.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from:$0) }
        // Migrate the old default once. Explicitly recorded shortcuts survive upgrades.
        if !settings.bool(forKey:"soloShortcutVersion"), saved == .fallback {
            binding = .standard
        } else { binding = saved ?? .standard }
    }

    private func fire() {
        detector.cancel()
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPress > 0.15, !recording, NSApp.modalWindow == nil else { return }
        lastPress = now
        DispatchQueue.main.async { [weak self] in self?.toggle() }
    }

    func start() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context -> OSStatus in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let ok = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard ok == noErr && id.signature == 0x4a495653 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            owner.fire()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        local = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.flagsChanged,.leftMouseDown,.rightMouseDown,.scrollWheel]) {
            [weak self] event in
            guard let self, !self.recording else { return event }
            if !self.listening && self.binding.solo != nil {
                if event.type == .flagsChanged { self.handleFlags(event) } else { self.detector.cancel() }
            }
            guard event.type == .keyDown, let shortcut = self.carbonKey, NSApp.modalWindow == nil,
                  shortcut.code == event.keyCode,
                  event.modifierFlags.intersection([.command,.control,.option,.shift]) == shortcut.flags else { return event }
            if !event.isARepeat { self.fire() }
            return nil
        }
        register(binding)
    }

    private func carbon(_ value: Shortcut?) -> Bool {
        if value == carbonKey { return true }
        var candidate: EventHotKeyRef?
        if let value {
            let id = EventHotKeyID(signature:0x4a495653,id:UInt32(value.code) + value.carbon * 256)
            guard handler != nil, RegisterEventHotKey(UInt32(value.code),value.carbon,id,GetApplicationEventTarget(),
                                                     0,&candidate) == noErr, candidate != nil else { return false }
        }
        if let registered { UnregisterEventHotKey(registered) }
        registered = candidate
        carbonKey = value
        return true
    }

    func register(_ value: Shortcut) {
        cancelRecording()
        issue = nil
        if value.solo == nil && !carbon(value) {
            issue = "无法注册 \(value.title)，可能已被系统或其他应用占用。请换一个键。"
            return
        }
        stopModifier()
        binding = value
        if value.solo != nil {
            listen()
            if !carbon(listening ? nil : .fallback) {
                _ = carbon(nil)
                issue = "备用快捷键 ⌥J 已被占用，仍可使用菜单栏入口。"
            }
        }
        settings.set(try? JSONEncoder().encode(value),forKey:"shortcut")
        settings.set(true,forKey:"soloShortcutVersion")
    }

    func record() {
        if recording { cancelRecording(); return }
        recording = true
        detector.cancel()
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
        recording = false
        recorderDetector.cancel()
        detector.cancel()
    }

    // Aggregate counters catch shortcuts and mouse chords even if AppKit does not
    // deliver the intervening key. No printable key data is requested or retained.
    private static func detect(_ event: NSEvent, using recognizer: inout ModifierTap) -> SoloModifier? {
        guard let modifier = SoloModifier(keyCode:event.keyCode) else { recognizer.cancel(); return nil }
        let flags = event.modifierFlags.intersection([.command,.option,.control,.shift,.function])
        let activity = [CGEventType.keyDown,.keyUp,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel]
            .reduce(UInt32(0)) { $0 &+ CGEventSource.counterForEventType(.combinedSessionState,eventType:$1) }
        return recognizer.handle(code:event.keyCode,down:flags.contains(modifier.flag),
                                 mixed:!flags.subtracting(modifier.flag).isEmpty || NSEvent.pressedMouseButtons != 0,
                                 time:event.timestamp,activity:activity)
    }

    private func handleFlags(_ event: NSEvent) {
        guard !recording, let selected = binding.solo else { detector.cancel(); return }
        if Self.detect(event, using:&detector) == selected { fire() }
    }

    func requestAccess() {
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
                    owner.detector.cancel()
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
        detector.cancel()
        listening = false
    }

    func stop() {
        cancelRecording()
        stopModifier()
        if let local { NSEvent.removeMonitor(local); self.local = nil }
        _ = carbon(nil)
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}
