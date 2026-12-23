import Foundation
import notify
import CryptoKit

/// Only menu labels, permitted roots and a per-configuration address cross the
/// process boundary. The sandboxed Finder extension never receives file contents.
public struct FinderMenu: Codable, Equatable {
    public struct Entry: Codable, Equatable {
        public let id, title, suffix: String
    }
    public let epoch: UUID
    public let roots: [URL]
    public let entries: [Entry]
    public init(_ options: FinderOptions, roots: [URL]) {
        epoch = UUID()
        self.roots = options.offersFiles ? roots : []
        entries = options.offersFiles ? options.templates.filter(\.visible).map {
            Entry(id:$0.id,title:$0.name,suffix:$0.suffix)
        } : []
    }
    public func accepts(_ target: URL, id: String) -> Bool {
        entries.contains { $0.id == id } && FinderCreate.allows(target,under:roots)
    }
}

public struct FinderRequest: Codable {
    public let epoch: UUID
    public let folder: URL
    public let id: String
}

public final class FinderChannel {
    private let file: URL
    private let prefix: String
    private var notification: Int32 = -1
    private var port: CFMessagePort?
    private var deliver: ((FinderRequest) -> Void)?
    private var active: FinderMenu?
    private let instance = UUID()

    public init(root: URL, prefix: String) {
        file = root.appendingPathComponent("JarvisFinderMenu.json")
        self.prefix = prefix
    }
    public static func shared() -> FinderChannel? {
        guard let name = Bundle.main.object(forInfoDictionaryKey:"JarvisFinderGroup") as? String,
              !name.isEmpty, let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:name)
        else { return nil }
        return FinderChannel(root:root,prefix:name)
    }

    public func observe(_ change: @escaping () -> Void) {
        if notification >= 0 { notify_cancel(notification) }
        notify_register_dispatch(prefix + ".menu",&notification,.main) { _ in change() }
    }

    private func name(_ menu: FinderMenu) -> CFString { (prefix + "." + menu.epoch.uuidString) as CFString }

    public func read() -> FinderMenu? {
        guard let bytes = try? Data(contentsOf:file), bytes.count < 65536,
              let menu = try? JSONDecoder().decode(FinderMenu.self,from:bytes),
              !menu.entries.isEmpty, !menu.roots.isEmpty,
              CFMessagePortCreateRemote(nil,name(menu)) != nil else { return nil }
        return menu
    }

    // After an extension update, Finder can ask two processes for the same
    // background menu. Keep just the latest short-lived claim, with no path
    // or user data in the shared file. Never wait for another extension.
    private struct Claim: Codable {
        let instance: UUID
        let key: Data
        let at: TimeInterval
    }
    public func claim(_ menu: FinderMenu, folder: URL) -> Bool {
        let lock = file.deletingLastPathComponent().appendingPathComponent("JarvisFinderMenu.claim")
        let fd = open(lock.path,O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK,0o600)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        let key = Data(SHA256.hash(data:Data((menu.epoch.uuidString + folder.path).utf8)))
        let now = ProcessInfo.processInfo.systemUptime
        if let bytes = try? handle.read(upToCount:512),
           let last = try? JSONDecoder().decode(Claim.self,from:bytes),
           last.instance != instance, last.key == key, (0..<0.15).contains(now - last.at) { return false }
        do {
            let data = try JSONEncoder().encode(Claim(instance:instance,key:key,at:now))
            try handle.seek(toOffset:0)
            try handle.write(contentsOf:data)
            try handle.truncate(atOffset:UInt64(data.count))
            return true
        } catch { return false }
    }

    /// A click from a menu opened before any preference change is invalid.
    @discardableResult public func send(menu: FinderMenu, folder: URL, id: String) -> Bool {
        guard menu.accepts(folder,id:id), read() == menu, let port = CFMessagePortCreateRemote(nil,name(menu)),
              let data = try? JSONEncoder().encode(FinderRequest(epoch:menu.epoch,folder:folder,id:id))
        else { return false }
        return CFMessagePortSendRequest(port,1,data as CFData,0.25,0,nil,nil) == kCFMessagePortSuccess
    }

    public func publish(_ menu: FinderMenu, handle: @escaping (FinderRequest) -> Void) throws {
        disconnect()
        defer { notify_post(prefix + ".menu") }
        if !menu.roots.isEmpty && !menu.entries.isEmpty {
            var ctx = CFMessagePortContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),
                                           retain:nil,release:nil,copyDescription:nil)
            let forward: CFMessagePortCallBack = { _, message, payload, info in
                guard message == 1, let payload, CFDataGetLength(payload) <= 16384, let info else { return nil }
                let owner = Unmanaged<FinderChannel>.fromOpaque(info).takeUnretainedValue()
                owner.receive(payload as Data)
                return nil
            }
            guard let local = CFMessagePortCreateLocal(nil,name(menu),forward,&ctx,nil) else {
                throw CocoaError(.featureUnsupported)
            }
            port = local
            active = menu
            deliver = handle
            CFMessagePortSetDispatchQueue(local,.main)
        }
        do { try JSONEncoder().encode(menu).write(to:file,options:.atomic) }
        catch { invalidate(); throw error }
    }

    private func receive(_ data: Data) {
        guard let request = try? JSONDecoder().decode(FinderRequest.self,from:data),
              let active, active.epoch == request.epoch, active.accepts(request.folder,id:request.id)
        else { return }
        deliver?(request)
    }

    public func invalidate() {
        let published = active != nil
        disconnect()
        if published { notify_post(prefix + ".menu") }
    }

    private func disconnect() {
        active = nil
        deliver = nil
        if let port { CFMessagePortInvalidate(port) }
        port = nil
    }

    deinit {
        if notification >= 0 { notify_cancel(notification) }
        invalidate()
    }
}
