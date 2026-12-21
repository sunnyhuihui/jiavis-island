import Foundation
import CloudKit
import IslandCore

/// No background timer while idle. Fetch replies only while the Hook is waiting on this Mac.
final class WatchCloud {
    static var available: Bool { WristCloudStore.configured }
    var status: (String) -> Void = { _ in }
    var answer: (WristChoice) -> Void = { _ in }
    private let store = WristCloudStore()
    private var pending = [UUID:WristEvent]()
    private var published = Set<UUID>()
    private var uploads = [UUID:Task<Void,Never>]()
    private var reader: Task<Void,Never>?
    private var source = ""
    private var stopped = false

    func start(_ done: @escaping (Bool) -> Void) {
        guard let store else { done(false); return }
        let key = "watchCloudSource"
        source = UserDefaults.standard.string(forKey:key) ?? UUID().uuidString
        UserDefaults.standard.set(source,forKey:key)
        Task { @MainActor [weak self] in
            guard let self, !self.stopped else { return }
            do {
                try await store.check()
                guard !self.stopped else { return }
                try await store.clearPrevious(source:self.source)
                if !self.stopped { done(true) }
            } catch { done(false) }
        }
    }

    func stop() {
        stopped = true
        reader?.cancel()
        let ids = Array(published)
        guard let store, !ids.isEmpty else { return }
        Task { try? await store.delete(ids) }
    }

    func publish(_ event: WristEvent) {
        guard let store, !stopped else { return }
        let id = event.id
        uploads[id] = Task { @MainActor [self] in
            defer { uploads[id] = nil }
            do {
                guard !stopped, event.expires > Date() else { return }
                try await store.publish(event,source:source)
                guard !stopped, event.expires > Date() else { try? await store.delete([id]); return }
                published.insert(id)
                if event.canRespond(at:Date()) {
                    pending[id] = event
                    listen()
                }
                status("已交给 iCloud，手表送达时间由系统决定。")
                expire(id,at:event.expires)
            } catch { status("提醒未确认送达，请在 Mac 处理。") }
        }
    }

    private func listen() {
        guard reader == nil, let store else { return }
        reader = Task { @MainActor [self] in
            defer { reader = nil }
            while !stopped && !Task.isCancelled {
                pending = pending.filter { $0.value.canRespond(at:Date()) }
                if pending.isEmpty { return }
                do {
                    let rows = try await store.fetch(Array(pending.keys))
                    guard !stopped else { return }
                    for row in rows {
                        guard let id = UUID(uuidString:row.recordID.recordName), let event = pending[id],
                              let choice = WristCloudStore.choice(row,for:event) else { continue }
                        pending[id] = nil
                        answer(choice)
                    }
                } catch { status("正在等 iCloud 恢复，请优先在 Mac 处理。") }
                try? await Task.sleep(nanoseconds:2_500_000_000)
            }
        }
    }

    func resolve(_ id: UUID, _ result: WristEvent.Result) {
        guard let store else { return }
        let upload = uploads[id]
        Task { @MainActor [self] in
            await upload?.value
            pending[id] = nil
            guard !stopped, published.contains(id) else { return }
            do {
                try await store.resolve(id,result:result)
                status("已回传处理结果。")
            } catch { status("回执未能同步，以 Mac 客户端为准。") }
        }
    }

    private func expire(_ id: UUID, at time: Date) {
        // Keep receipts available briefly even when a reply came in at the deadline.
        DispatchQueue.main.asyncAfter(deadline:.now()+max(900,time.timeIntervalSinceNow)) { [weak self] in
            guard let self, !self.stopped, let store = self.store, self.published.remove(id) != nil else { return }
            Task { try? await store.delete([id]) }
        }
    }
}
