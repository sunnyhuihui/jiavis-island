import AppKit
import ApplicationServices

/// The Finder scripting dictionary exposes a writable target on a Finder
/// window. Address it by id after checking the visible tab, never by keystrokes.
enum FinderNavigation {
    private typealias Descriptor = NSAppleEventDescriptor
    static let bundleID = "com.apple.finder"
    private static func code(_ value: String) -> UInt32 { value.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }

    static func permission(ask: Bool = false) -> OSStatus {
        let app = Descriptor(bundleIdentifier:bundleID)
        return AEDeterminePermissionToAutomateTarget(app.aeDesc,typeWildCard,typeWildCard,ask)
    }

    private static func reference(_ kind: String, _ form: String, _ data: Descriptor,
                                  in parent: Descriptor? = nil) -> Descriptor? {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode:code(kind)),forKeyword:AEKeyword(keyAEDesiredClass))
        record.setDescriptor(Descriptor(enumCode:code(form)),forKeyword:AEKeyword(keyAEKeyForm))
        record.setDescriptor(data,forKeyword:AEKeyword(keyAEKeyData))
        record.setDescriptor(parent ?? Descriptor.null(),forKeyword:AEKeyword(keyAEContainer))
        return record.coerce(toDescriptorType:typeObjectSpecifier)
    }
    private static func property(_ property: String, of target: Descriptor?) -> Descriptor? {
        guard let target else { return nil }
        return reference("prop","prop",Descriptor(typeCode:code(property)),in:target)
    }
    private static func event(_ target: Descriptor?, to value: Descriptor? = nil) -> Descriptor? {
        guard let target else { return nil }
        let request = Descriptor(eventClass:kAECoreSuite,eventID:value == nil ? kAEGetData : kAESetData,
                                 targetDescriptor:Descriptor(bundleIdentifier:bundleID),
                                 returnID:AEReturnID(kAutoGenerateReturnID),transactionID:AETransactionID(kAnyTransactionID))
        request.setParam(target,forKeyword:keyDirectObject)
        if let value { request.setParam(value,forKeyword:keyAEData) }
        guard let reply = try? request.sendEvent(options:[.waitForReply,.neverInteract,.dontRecord],timeout:0.8),
              (reply.paramDescriptor(forKeyword:keyErrorNumber)?.int32Value ?? 0) == 0 else { return nil }
        return reply.paramDescriptor(forKeyword:keyDirectObject) ?? Descriptor.null()
    }

    static func current() -> (id:Int32, folder:URL)? {
        let front = reference("brow","indx",Descriptor(int32:1))
        guard let id = event(property("ID  ",of:front))?.int32Value, id > 0,
              let window = reference("brow","ID  ",Descriptor(int32:id)),
              let raw = event(property("pURL",of:property("fvtg",of:window)))?.stringValue,
              let folder = URL(string:raw), folder.isFileURL, (folder.host ?? "").isEmpty,
              event(property("ID  ",of:front))?.int32Value == id else { return nil }
        return (id,folder.standardizedFileURL)
    }

    /// Call on the navigation queue. A changed tab cancels the jump instead of
    /// silently opening a second Finder window or redirecting another one.
    static func jump(from original: URL, to destination: URL, stillCurrent: () -> Bool) -> Bool {
        guard stillCurrent(), permission() == noErr, let front = current(),
              front.folder.path == original.standardizedFileURL.path, stillCurrent(),
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID else { return false }
        let window = reference("brow","ID  ",Descriptor(int32:front.id))
        let ref = Descriptor(fileURL:destination)
        guard event(property("fvtg",of:window),to:ref.coerce(toDescriptorType:typeAlias) ?? ref) != nil else { return false }
        for _ in 0..<6 {
            if let updated = current(), updated.id == front.id,
               updated.folder.path == destination.standardizedFileURL.path { return true }
            Thread.sleep(forTimeInterval:0.04)
        }
        return false
    }
}
