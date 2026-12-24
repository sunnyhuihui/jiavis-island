import AppKit
import IslandCore

extension IslandModel {
    var focused: AgentSession? {
        guard let selected else { return nil }
        return activity.first(where:{ $0.id == selected.id }) ?? selected
    }

    func openSession(_ item: AgentSession) {
        if hideProjects { jump(item); return }
        if !expanded || tab != .activity { show(.activity,true) }
        locked = true
        showTools = false
        selected = item
        transcript = []
        loadDetail(limit:40)
        resize()
    }

    func loadDetail(limit: Int) {
        guard let id = selected?.id, !hideProjects else { return }
        detailGeneration &+= 1
        let generation = detailGeneration
        detailLimit = limit
        reading = true
        inspect(id,limit,showTools) { [weak self] steps,hasEarlier in
            guard let self, self.detailGeneration == generation, self.selected?.id == id, !self.hideProjects else { return }
            if self.reading { self.reading = false }
            if self.hasEarlier != hasEarlier { self.hasEarlier = hasEarlier }
            if steps != self.transcript { self.transcript = steps }
        }
    }

    func closeDetail() {
        guard selected != nil else { return }
        detailGeneration &+= 1
        selected = nil
        reading = false
        transcript = []
        hasEarlier = false
        inspect(nil,0,false) { _,_ in }
        if expanded { resize() }
    }

    func notice(_ item: AgentSession) {
        if item.state == .waiting { openSession(item) } else { jump(item) }
    }

    func accept(_ request: AgentRequest) {
        if let kind = request.step {
            if !hideProjects {
                let key = request.session.id
                if ephemeral.count >= 24, ephemeral[key] == nil,
                   let first = ephemeral.min(by:{ ($0.value.last?.date ?? .distantPast) < ($1.value.last?.date ?? .distantPast) }) {
                    ephemeral[first.key] = nil
                }
                let next = SessionStep(kind,request.input,date:request.session.updatedAt)
                ephemeral[key] = Array(((ephemeral[key] ?? []) + [next]).suffix(40))
                if selected?.id == key { objectWillChange.send() }
                phone.changed(key)
            }
            reply(AgentDecision(request.id,.received)) { _ in }
            return
        }
        guard interactive, !hideProjects, request.deadline > Date() else {
            reply(AgentDecision(request.id,.handoff)) { _ in }
            return
        }
        if autoRespond(request) { return }
        let alreadyShown = sessions.contains { $0.id == request.session.id && $0.state == .waiting &&
            request.session.updatedAt.timeIntervalSince($0.updatedAt) < 2 }
        pending.append(request)
        if watch.active { watch.accepted(request) }
        if !alreadyShown || trustCount(request.session) != nil { notify([request.session]) }
    }

    func finish(_ id: UUID) {
        guard let request = pending.first(where:{ $0.id == id }) else { return }
        pending.removeAll { $0.id == id }
        watch.finish(id)
        if toast == request.session { toast = nil; resize() }
    }

    func handoffAll() {
        if !trusted.isEmpty { trusted.removeAll() }
        if let toast, pending.contains(where:{ $0.session == toast }) { self.toast = nil; resize() }
        for request in pending {
            watch.finish(request.id)
            reply(AgentDecision(request.id,.handoff)) { _ in }
        }
        if !pending.isEmpty { pending.removeAll() }
    }

    func respond(_ request: AgentRequest, _ answer: AgentDecision) {
        guard interactive, !hideProjects, pending.contains(request), request.accepts(answer) else {
            report("请求已过期或内容过长，请返回客户端确认")
            return
        }
        guard answer.action != .remember || canSaveRule() else { report("请先检查设置中的自动确认规则"); return }
        reply(answer) { [weak self] sent in
            guard let self else { return }
            guard sent else { self.report("连接已关闭，请在客户端处理"); return }
            if answer.action == .remember, let rule = request.document {
                self.saveRule(rule)
            } else {
                switch answer.action {
                case .deny: self.report("已发送拒绝反馈")
                case .answer: self.report("已发送回答")
                case .once: self.report("已发送单次许可")
                default: self.report(request.isScript ? "已交回脚本处理" : "已交回客户端处理")
                }
            }
        }
    }
}

extension Preferences {
    var canAddRule: Bool { policy.enabled || policy.rules.isEmpty }

    /// Only persist after a live, explicit answer. Do not enable a disabled group of old rules.
    func remember(_ rule: ReadRule) {
        let file = bridge.policy
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let valid = (try? ReadRule(project:URL(fileURLWithPath:rule.project),file:URL(fileURLWithPath:rule.file))) == rule
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let saved = FileManager.default.fileExists(atPath:file.path)
                    ? try? LocalData.read(ApprovalPolicy.self,at:file) : ApprovalPolicy()
                guard valid, self.canAddRule, saved == self.policy else {
                    self.model.report("本次已允许，文档或规则有变化，未保存新规则")
                    return
                }
                var next = self.policy
                next.enabled = true
                next.rules.removeAll { $0.id == rule.id }
                next.rules.append(rule)
                self.setPolicy(next)
                self.model.report(self.policy == next ? "已允许，文档内容变化后会再询问" : "本次已允许，规则保存失败")
            }
        }
    }
}
