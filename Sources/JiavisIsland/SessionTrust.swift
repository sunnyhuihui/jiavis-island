import AppKit
import IslandCore

/// Deliberately not Codable. Each grant lives only in this process, for one exact
/// session (including a Claude child ID) and working directory.
struct SessionGrant: Equatable {
    let token = UUID()
    let provider: String
    let directory: String
    var count = 0
    var lastApproval = Date.distantPast

    static func client(_ item: AgentSession) -> HookInstaller.Client? {
        guard item.origin != "脚本", item.cwd?.hasPrefix("/") == true else { return nil }
        if item.provider == "Codex", item.id.hasPrefix("codex:") { return .codex }
        if item.provider == "Claude Code", item.id.hasPrefix("claude:") { return .claude }
        return nil
    }

    func matches(_ item: AgentSession) -> Bool {
        Self.client(item) != nil && item.provider == provider && item.cwd == directory
    }

    /// Never synthesize a choice, a credential or a response to an interactive prompt.
    static func requiresPerson(_ request: AgentRequest) -> Bool {
        guard request.event == "PermissionRequest", !request.isScript, request.questions.isEmpty else { return true }
        let text = (request.tool + "\n" + request.input).lowercased()
        return ["密码","口令","验证码","授权码","两步验证","指纹","人机验证","管理员权限",
                "登录","身份验证","面容识别","手动确认","请用户","输入密钥","一次性代码",
                "password","passwd","passphrase","passcode","keychain","credential","touch id",
                "administrator privileges","request_user_input","askuser","ask_user","askquestion",
                "ask_question","login","sign-in","signin","authenticate","oauth","captcha",
                "one-time code","security code","verify identity","sign in","face id","manual approval"].contains(where:text.contains)
            || text.range(of:#"\b(sudo|sudoedit|doas|su|security|ssh-add|otp|totp|2fa|mfa|pin|auth|unlock|askpass)\b"#,
                          options:.regularExpression) != nil
    }
}

extension IslandModel {
    func trustCount(_ item: AgentSession) -> Int? {
        guard let grant = trusted[item.id], grant.matches(item) else { return nil }
        return grant.count
    }

    func toggleTrust(_ item: AgentSession) {
        if trustCount(item) != nil { endTrust(item); return }
        guard !hideProjects, let client = SessionGrant.client(item) else { return }
        let connected = interactive && channelAvailable && (hookInstalled(client) ||
            pending.contains { $0.session.id == item.id && !$0.isScript })
        busy = true
        defer { busy = false }
        activate()
        let alert = NSAlert()
        if !connected {
            alert.messageText = "先接入 \(item.provider) 的审批"
            alert.informativeText = "请在「接入 Agent」启用对应 Hook 和「在刘海确认与回复」。接入后，仍需在目标会话单独开启托管。"
            alert.addButton(withTitle:"前往设置")
            alert.addButton(withTitle:"取消")
            if alert.runModal() == .alertFirstButtonReturn { openIntegrations() }
            return
        }
        alert.alertStyle = .warning
        alert.messageText = "开启本次会话托管？"
        alert.informativeText = "\(item.provider) · \(item.title ?? item.project)  #\(item.id.suffix(6))\n\(item.cwd ?? "")\n\n此会话当前和后续的权限请求会自动获准，包括执行命令、修改或删除文件。问题和识别出的身份验证仍由你处理。仅对可信任务开启。\n\n点会话旁的盾牌即可停止，退出工作台后自动失效。"
        alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:"开启托管")
        guard alert.runModal() == .alertSecondButtonReturn,
              activity.contains(where:{ $0.id == item.id && $0.provider == item.provider && $0.cwd == item.cwd })
        else { return }
        enableTrust(item)
    }

    func enableTrust(_ item: AgentSession) {
        guard interactive, !hideProjects, SessionGrant.client(item) != nil, let path = item.cwd else { return }
        trusted[item.id] = SessionGrant(provider:item.provider,directory:path)
        for request in pending where request.session.id == item.id {
            if autoRespond(request) { finish(request.id) }
        }
    }

    func endTrust(_ item: AgentSession) { trusted[item.id] = nil }

    func autoRespond(_ request: AgentRequest) -> Bool {
        let id = request.session.id
        let once = AgentDecision(request.id,.once)
        guard interactive, !hideProjects, let grant = trusted[id], grant.matches(request.session),
              sessions.first(where:{ $0.id == id }).map(grant.matches) != false,
              !SessionGrant.requiresPerson(request), request.accepts(once) else { return false }
        reply(once) { [weak self] sent in
            guard let self, var current = self.trusted[id], current.token == grant.token else { return }
            guard sent else {
                self.trusted[id] = nil
                self.report("审批连接已断开，托管已停止，请返回客户端确认")
                return
            }
            current.count += 1
            current.lastApproval = Date()
            self.trusted[id] = current
        }
        return true
    }
}
