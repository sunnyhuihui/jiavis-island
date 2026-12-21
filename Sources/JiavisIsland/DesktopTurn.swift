import AppKit
import ApplicationServices
import IslandCore

/// Optional control of the client's *already selected* conversation. Only read
/// structural roles, the active header, editor and its named controls on demand.
/// No global keystrokes, screen capture, clipboard injection or sidebar clicks.
enum DesktopTurn {
    static func bundle(_ item: AgentSession) -> String? {
        guard item.origin != "脚本" else { return nil }
        if item.provider == "Codex", item.id.hasPrefix("codex:"), UUID(uuidString:item.sessionID) != nil {
            return "com.openai.codex"
        }
        if item.provider == "WorkBuddy", item.id.hasPrefix("workbuddy:") { return "com.tencent.workbuddy.mac" }
        return nil
    }

    static func matches(_ item: AgentSession, document: URL?, title: String, unique: Bool) -> Bool {
        if item.provider == "Codex", let document {
            let parts = document.pathComponents
            if parts.dropLast().last == "threads" || document.host == "threads" {
                return ["codex","app"].contains(document.scheme) &&
                    parts.last?.lowercased() == item.sessionID.lowercased()
            }
        }
        guard unique, let name = item.title, name.count < 100, !name.isEmpty else { return false }
        return name == title.split(whereSeparator:\.isWhitespace).joined(separator:" ")
    }

    static func emptyEditor(_ value: String, provider: String) -> Bool {
        let text = value.trimmingCharacters(in:CharacterSet(charactersIn:"\u{feff}\u{200b}\r\n"))
        if text.isEmpty { return true }
        return provider == "WorkBuddy" && value.hasPrefix("\u{feff}") &&
            text == "今天帮你做些什么？@ 添加上下文，/调用技能与指令"
    }

    static func deliver(_ command: TurnCommand, to item: AgentSession, unique: Bool) -> TurnResult {
        guard command.valid, item.isLive, AXIsProcessTrusted(), let id = bundle(item) else { return .noConnection }
        let clients = NSRunningApplication.runningApplications(withBundleIdentifier:id).filter { !$0.isTerminated }
        guard clients.count == 1, let client = clients.first else { return .noConnection }
        let app = AXUIElementCreateApplication(client.processIdentifier)
        AXUIElementSetMessagingTimeout(app,0.25)
        let end = ProcessInfo.processInfo.systemUptime + 2
        func locate() -> Editor? {
            guard let window = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute),
                  window.string(kAXRoleAttribute) == kAXWindowRole,
                  !window.nodes(kAXChildrenAttribute).contains(where:{ $0.string(kAXRoleAttribute) == kAXSheetRole }) else { return nil }
            return find(window:window,item:item,unique:unique,end:end)
        }
        guard let editor = locate() else { return .noConnection }
        switch command {
        case .interrupt:
            guard let button = editor.control(stop:true) else { return .changed }
            return button.press() ? .stopping : .uncertain
        case .steer(let text):
            guard let initial = editor.field.string(kAXValueAttribute) else { return .noConnection }
            guard emptyEditor(initial,provider:item.provider) else { return .draft }
            var settable: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(editor.field,kAXValueAttribute as CFString,&settable) == .success,
                  settable.boolValue else { return .noConnection }
            // Keep the verified element. Never search for a different empty editor after writing.
            guard AXUIElementSetAttributeValue(editor.field,kAXValueAttribute as CFString,text as CFString) == .success
            else { return .uncertain }
            guard let next = locate(), CFEqual(next.field,editor.field),
                  next.field.string(kAXValueAttribute) == text else { return .uncertain }
            guard let send = next.control(stop:false) else { return .manualSend }
            return send.press() ? .submitted : .uncertain
        }
    }

    private struct Editor {
        let field: AXUIElement
        let buttons: [AXUIElement]
        func labels(stop: Bool) -> [String] {
            stop ? ["停止","停止生成","停止回答","停止响应","停止任务","停止运行","中断",
                                  "Stop","Stop generating","Stop response","Interrupt","Stop task"] :
                                 ["发送","发送消息","发送指引","指引","引导","Send","Send message","Steer"]
        }
        var isComposer: Bool {
            let known = labels(stop:true) + labels(stop:false)
            return buttons.contains { known.contains($0.label) }
        }
        func control(stop: Bool) -> AXUIElement? {
            let allowed = labels(stop:stop)
            let available = buttons.filter { allowed.contains($0.label) && $0.value(kAXEnabledAttribute) as? Bool == true }
            return available.count == 1 ? available.first : nil
        }
    }

    private static func find(window: AXUIElement, item: AgentSession, unique: Bool, end: TimeInterval) -> Editor? {
        let doc = window.string(kAXDocumentAttribute).flatMap(URL.init(string:))
        var queue: [(AXUIElement,Int)] = [(window,0)]
        var index = 0
        var identity = matches(item,document:doc,title:"",unique:false)
        var editor: Editor?
        let containers = [kAXGroupRole,kAXScrollAreaRole,kAXSplitGroupRole,kAXToolbarRole,"AXWebArea","AXGenericElement"]
        let markers = item.provider == "WorkBuddy" ? ["对话内搜索","Search in conversation"] :
            ["线程选项","对话选项","切换终端","打开终端","Thread actions","Thread options","Toggle terminal"]
        while index < queue.count && index < 240 && ProcessInfo.processInfo.systemUptime < end {
            let (parent,depth) = queue[index]
            index += 1
            if depth > 12 { continue }
            let children = parent.nodes(kAXChildrenAttribute)
            guard children.count <= 40 else { continue }
            var labels = [AXUIElement](), buttons = [AXUIElement](), fields = [AXUIElement]()
            var groups = [AXUIElement]()
            for child in children {
                guard let role = child.string(kAXRoleAttribute) else { continue }
                switch role {
                case kAXTextAreaRole: fields.append(child)
                case kAXButtonRole,kAXPopUpButtonRole: buttons.append(child)
                case kAXStaticTextRole: labels.append(child)
                default:
                    if role == "AXWebArea", item.provider == "Codex",
                       let url = child.value(kAXURLAttribute) as? URL,
                       url.host == "threads" || url.pathComponents.dropLast().last == "threads" {
                        guard matches(item,document:url,title:"",unique:false) else { return nil }
                        identity = true
                    }
                    if containers.contains(role) { groups.append(child) }
                }
            }
            if !identity, !labels.isEmpty, labels.count <= 2, buttons.contains(where:{ markers.contains($0.label) }) {
                identity = labels.contains { matches(item,document:doc,title:$0.string(kAXValueAttribute) ?? "",unique:unique) }
            }
            if fields.count == 1, let field = fields.first {
                // WorkBuddy nests the send/stop button in its composer's controls row.
                for group in groups {
                    buttons += group.nodes(kAXChildrenAttribute).prefix(16).filter { $0.string(kAXRoleAttribute) == kAXButtonRole }
                }
                let found = Editor(field:field,buttons:buttons)
                if found.isComposer { editor = found }
            }
            if let editor, identity { return editor }
            queue.append(contentsOf:groups.map { ($0,depth+1) })
        }
        return nil
    }
}

private extension AXUIElement {
    func value(_ key: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self,key as CFString,&raw) == .success else { return nil }
        return raw
    }
    func string(_ key: String) -> String? { value(key) as? String }
    func element(_ key: String) -> AXUIElement? {
        guard let raw = value(key), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }
    func nodes(_ key: String) -> [AXUIElement] { value(key) as? [AXUIElement] ?? [] }
    var label: String {
        [kAXTitleAttribute,kAXDescriptionAttribute,kAXHelpAttribute].lazy.compactMap { self.string($0) }
            .first(where:{ !$0.isEmpty }) ?? ""
    }
    func press() -> Bool { AXUIElementPerformAction(self,kAXPressAction as CFString) == .success }
}
