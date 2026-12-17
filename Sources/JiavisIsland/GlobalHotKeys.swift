import AppKit
import Carbon

/// Register exact chords with the system. Unbound keys stay in the foreground app.
final class GlobalHotKeys {
    private var handler: EventHandlerRef?
    private var registered: [UInt32: (key: Shortcut, ref: EventHotKeyRef)] = [:]
    private var pressed = Set<UInt32>()
    var perform: (Shortcut) -> Void = { _ in }

    func start() {
        guard handler == nil else { return }
        var specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context -> OSStatus in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let ok = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard ok == noErr, id.signature == 0x4a495653 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<GlobalHotKeys>.fromOpaque(context).takeUnretainedValue()
            return owner.handle(id.id, down:GetEventKind(event) == kEventHotKeyPressed) ? noErr : OSStatus(eventNotHandledErr)
        }, specs.count, &specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func contains(_ key: Shortcut) -> Bool { registered[key.identifier] != nil }

    func install(_ key: Shortcut) -> Bool {
        if contains(key) { return true }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature:0x4a495653, id:key.identifier)
        guard handler != nil, RegisterEventHotKey(UInt32(key.code), key.carbon, id, GetApplicationEventTarget(),
                                                  UInt32(kEventHotKeyExclusive), &ref) == noErr, let ref else { return false }
        registered[id.id] = (key, ref)
        return true
    }

    func retain(_ keys: Set<UInt32>) {
        for id in registered.keys where !keys.contains(id) {
            if let entry = registered.removeValue(forKey:id) { UnregisterEventHotKey(entry.ref) }
            pressed.remove(id)
        }
    }

    /// The key-up edge, not a time-based debounce, enables the next activation.
    @discardableResult
    func handle(_ id: UInt32, down: Bool) -> Bool {
        guard let entry = registered[id] else { return false }
        if down {
            if pressed.insert(id).inserted { perform(entry.key) }
        } else {
            pressed.remove(id)
        }
        return true
    }

    func stop() {
        retain([])
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}
