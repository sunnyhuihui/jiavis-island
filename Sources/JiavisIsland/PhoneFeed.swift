import Foundation
import IslandCore

/// One renewable, short-lived read subscription per pairing. All state and
/// revocation checks are on the main queue. Rendering happens off that queue.
final class PhoneFeed {
    private let render = DispatchQueue(label:"app.jiavis.island.phone.preview",qos:.userInitiated)
    private(set) var key: String?
    private(set) var conversation: UUID?
    private var lease: UUID?
    private var page = 0
    private var generation = UUID()
    private var expires = Date.distantPast
    private var rows = [SessionStep]()
    private var document: PhoneDocument?
    private var preview: MobilePreview?
    private var previewUntil = Date.distantPast
    private var dirty = false
    private var rendering = false
    private var files = false
    var following: Bool { key != nil && expires > Date() }

    func start(_ action: MobileAction, item: AgentSession, files: Bool, model: IslandModel) {
        let next = action.page ?? 0
        if conversation == action.target, key == item.id, next == page, self.files == files {
            expires = Date()+65
            lease = action.id
            return
        }
        stop(model)
        self.files = files
        key = item.id
        page = next
        conversation = action.target
        lease = action.id
        expires = Date()+65
        let current = generation
        let receive: ([SessionStep]) -> Void = { [weak self] values in
            guard let self, self.generation == current, self.following else { return }
            self.rows = values
            self.dirty = true
        }
        if let follow = model.followPhone { follow(item.id,receive) }
        else { model.mobileSteps(item.id,receive) }
    }

    func stop(_ model: IslandModel?, ifLease: UUID? = nil) {
        guard ifLease == nil || ifLease == lease else { return }
        if key != nil { model?.followPhone?(nil,{ _ in }) }
        generation = UUID()
        lease = nil
        key = nil
        conversation = nil
        rows = []
        preview = nil
        document = nil
        dirty = false
        rendering = false
        expires = .distantPast
    }

    func changed(_ id: String) { if key == id { dirty = true } }

    func populate(_ frame: inout MobileFrame, model: IslandModel, files: Bool) {
        guard let key else { return }
        guard frame.canRead, following, let conversation,
              let item = model.activity.first(where:{ $0.id == key }),
              frame.tasks.contains(where:{ $0.conversation == conversation }) else { stop(model); return }
        if self.files != files { stop(model); return }
        if dirty && !rendering {
            let current = generation
            dirty = false
            rendering = true
            let content = model.runs.rows(key,fallback:rows + (model.ephemeral[key] ?? []))
            let live = model.runs.owns(key)
            let prior = document?.references ?? [:]
            let index = page
            let home = model.runs.home
            render.async { [weak self] in
                let doc = PhoneDocument(conversation:conversation,rows:content,cwd:item.cwd,files:files,
                                        live:live,page:index,prior:prior,home:home)
                DispatchQueue.main.async { [weak self] in
                    guard let self, current == self.generation else { return }
                    self.rendering = false
                    self.document = doc
                }
            }
        }
        if let preview, previewUntil <= Date() || document?.references[preview.id] == nil { self.preview = nil }
        frame.detail = document?.detail
        frame.preview = preview
    }

    func fetch(_ action: MobileAction, reply: @escaping (Bool,String) -> Void) {
        guard following, let target = action.target, let source = document?.references[target],
              files || { if case .text = source { return true }; return false }() else {
            return reply(false,"附件已失效，请重新打开会话")
        }
        let current = generation
        render.async { [weak self] in
            let result = PhoneDocument.preview(target,source:source,page:action.page ?? 0)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current, self.following,
                      self.document?.references[target] == source else { return reply(false,"会话已切换") }
                guard let result else { return reply(false,"文件已移走、超出预览限制或无法读取") }
                self.preview = result
                self.previewUntil = Date()+6
                reply(true,"预览已就绪")
            }
        }
    }
}
