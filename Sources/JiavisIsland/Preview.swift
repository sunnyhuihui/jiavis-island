import SwiftUI
import AppKit
import IslandCore

#if DEBUG
@MainActor
enum Preview {
    static func render(_ destination: URL) throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try LocalData.ensure(destination)
        let library = Library(root: temp, defaults: Launcher.defaults())
        let finder = FinderFeature(root:temp)
        try save(FinderPermissionHelper(feature:finder).background(Color(nsColor:.windowBackgroundColor)),
                 to:destination.appendingPathComponent("authorization.png"),scheme:.light)
        finder.stop()
        let launcher = Launcher(library: library)
        launcher.side = 69
        launcher.optionActions = OptionAction.map(Set(launcher.bindings.keys),direct:true,windows:true)
        launcher.windowCount = 3
        func keyboard(_ file: String) throws {
            try save(LauncherView(model: launcher).frame(width: 1096, height: 504),
                     to: destination.appendingPathComponent(file + ".png"))
        }
        try keyboard("launcher")
        let choices = ["Utilities/Terminal", "Notes", "Calendar", "Calculator", "Reminders",
                       "Music", "Mail", "Photos", "Preview", "Maps"].compactMap {
            try? LinkTarget(file: URL(fileURLWithPath: "/System/Applications/\($0).app"))
        }
        launcher.previewPicker(16, applications: choices)
        try keyboard("picker")

        let suite = "jiavis-island.preview." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let island = IslandModel(library: library, defaults: defaults)
        let now = Date()
        func example(_ id: String, _ provider: String, _ title: String, _ project: String,
                     _ detail: String, _ state: AgentState, _ seconds: Double) -> AgentSession {
            var row = AgentSession(id: id, provider: provider, project: project, detail: detail,
                                   state: state, updatedAt: state == .waiting ? now - 26 : now)
            row.title = title
            row.startedAt = now - seconds
            return row
        }
        island.animate = false
        island.sessions = [
            example("claude:fa713", "Claude Code", "审阅 API 变更", "Atlas", "等待你的操作", .waiting, 182),
            example("codex:00000000-0000-4000-8000-0000000ba265", "Codex", "优化启动器搜索", "jiavis-island", "运行命令", .working, 792),
            example("workbuddy:bfd70", "WorkBuddy", "整理本周发布记录", "Studio", "整理回复", .working, 183),
            example("gemini:c13d1", "Gemini CLI", "检查文档链接", "Docs", "本轮结束", .completed, 94)
        ]
        island.sessions[1].quota = [
            Quota(label: "5 小时", usedPercent: 24, resetsAt: now + 9800),
            Quota(label: "7 天", usedPercent: 66, resetsAt: now + 259200)
        ]
        island.sessions[1].cwd = "/Projects/jiavis-island"
        island.sessions[1].contextRemaining = 136_480
        let notch = ZStack(alignment:.top) {
            LinearGradient(colors:[Color(red:0.93,green:0.97,blue:1),Color(red:0.87,green:0.85,blue:1)],
                           startPoint:.leading,endPoint:.trailing)
            IslandView(model:island).overlay(Circle().fill(Color(white:0.13)).frame(width:8,height:8))
        }.frame(width:540,height:61).clipShape(RoundedRectangle(cornerRadius:12))
        try save(notch,to:destination.appendingPathComponent("notch.png"))
        island.expanded = true
        try save(IslandView(model: island), to: destination.appendingPathComponent("activity.png"))
        try save(Cover(island: island), to: destination.appendingPathComponent("cover.png"))

        island.selected = island.sessions[1]
        island.transcript = [
            SessionStep(.user,"给快速启动器加上拼音首字母搜索，保留应用原名的匹配优先级。",date:now-125),
            SessionStep(.tool,"Read  ·  ApplicationCatalog.swift",date:now-92),
            SessionStep(.tool,"Bash  ·  swift run IslandChecks",date:now-47),
            SessionStep(.assistant,"""
                ## 启动器搜索
                已支持拼音和首字母。重名时，**应用原名**仍然优先。
                | 输入 | 结果 | 匹配方式 |
                | --- | --- | --- |
                | bwl | 备忘录 | 首字母 |
                | rili | 日历 | 全拼 |

                [查看搜索测试报告](./Search.html) · [查看改动](./Sources/ApplicationCatalog.swift)
                """,date:now-3)
        ]
        try save(IslandView(model:island),to:destination.appendingPathComponent("detail.png"))
        try save(IslandView(model:island),to:destination.appendingPathComponent("detail-light.png"),scheme:.light)
        island.transcript.removeAll()
        island.selected = island.sessions[0]
        let row: [String:Any] = ["cwd":"/Projects/Atlas","session_id":"fa713","tool_name":"AskUserQuestion",
            "hook_event_name":"PreToolUse","tool_input":["questions":[["header":"兼容策略","multiSelect":false,
                "question":"新增的分页字段应该怎样兼容旧版本？",
                "options":[["label":"保留旧字段","description":"新旧字段同时返回，方便旧版客户端过渡。"],
                           ["label":"发布 v2 接口","description":"在新接口中启用分页，旧接口保持不变。"],
                           ["label":"只修改文档"]]]]]]
        island.pending = [AgentRequest.hook(provider:"claude",event:"PreToolUse",row:row)!]
        try save(IslandView(model:island),to:destination.appendingPathComponent("question.png"),scheme:.light)
        let tool: [String:Any] = ["cwd":"/Projects/Atlas","session_id":"fa713","tool_name":"Edit",
            "hook_event_name":"PermissionRequest","tool_input":["file_path":"Sources/API/Page.swift",
                "old_string":"let pageSize = params.limit!",
                "new_string":"let pageSize = params.limit ?? 20",
                "replace_all":false]]
        island.pending = [AgentRequest.hook(provider:"claude",event:"PermissionRequest",row:tool)!]
        try save(IslandView(model:island),to:destination.appendingPathComponent("approval.png"))
        island.pending = []
        island.selected = nil
        island.animate = true
        try save(WatchPage(model:island,hub:island.watch,agents:{}).toggleStyle(.switch).controlSize(.small)
            .font(.system(size:13)).foregroundStyle(Color.letters).tint(.jade)
            .padding(20).frame(width:550).background(Color.ink),
            to:destination.appendingPathComponent("watch-settings.png"),scheme:.light)
        try save(AppearancePage(model:island,book:island.artwork).toggleStyle(.switch).padding(20).frame(width:530)
            .background(Color.ink),to:destination.appendingPathComponent("appearance.png"),scheme:.light)
        island.animate = false
        island.tab = .shelf
        var document = ShelfItem(try JSONDecoder().decode(LinkTarget.self, from: Data(
            #"{"kind":"文件","title":"交互设计稿.pdf","location":"file:///Users/Shared/Design/%E4%BA%A4%E4%BA%92%E8%AE%BE%E8%AE%A1%E7%A8%BF.pdf"}"#.utf8)))
        document.pinned = true
        island.shelf = try [
            document,
            ShelfItem(LinkTarget(website:"https://developer.apple.com/design", title:"Apple Design")),
            ShelfItem(LinkTarget(file: URL(fileURLWithPath:"/Applications"))),
            ShelfItem(LinkTarget(website:"https://github.com/sunnyhuihui/jiavis-island", title:"jiavis-island · GitHub"))
        ]
        try save(IslandView(model: island), to: destination.appendingPathComponent("shelf.png"))
        island.showingHistory = true
        island.recent = island.shelf.enumerated().map { ShelfReference(location:$0.element.target.location,
            date:now-Double(1 + $0.offset)*41140) }
        try save(IslandView(model:island),to:destination.appendingPathComponent("history.png"),scheme:.light)
    }

    private struct Cover: View {
        let island: IslandModel
        var body: some View {
            ZStack(alignment: .top) {
                Color(red: 0.043, green: 0.060, blue: 0.085)
                RadialGradient(colors: [.jade.opacity(0.28), .clear], center: .topTrailing,
                               startRadius: 55, endRadius: 630)
                RadialGradient(colors: [.indigo.opacity(0.44), .clear], center: .bottom,
                               startRadius: 10, endRadius: 415)
                Canvas { context, _ in
                    for n in 0..<38 {
                        let t = CGFloat(n)
                        var path = Path()
                        path.move(to: CGPoint(x: -20, y: 369 + t * 4))
                        path.addCurve(to: CGPoint(x: 1170, y: 65 + t * 6),
                                      control1: CGPoint(x: 400, y: 599 - t * 7),
                                      control2: CGPoint(x: 692, y: 525 + t * 7))
                        context.stroke(path, with: .color(Color.jade.opacity(0.24)), lineWidth: 0.65)
                    }
                }
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 9) {
                            JarvisLogo(book:island.artwork,size:56)
                            Text("jiavis-island").font(.system(size: 51, weight: .bold, design: .rounded))
                        }
                        Text("贾维斯刘海工作台").font(.system(size: 27, weight: .semibold))
                        Text("跟进 Agent 进度 · 暂存文件 · 一键启动")
                            .font(.system(size: 18)).foregroundStyle(.white.opacity(0.78))
                        HStack(spacing: 9) {
                            Text("⌥  Option").font(.system(size: 14, weight: .medium, design: .rounded))
                                .foregroundStyle(Color.jade).padding(.horizontal, 11).padding(.vertical, 6)
                                .background(Color.jade.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                            Text("唤起启动器").font(.system(size: 14))
                        }.padding(.top, 17)
                    }.padding(.top, 83)
                    Spacer()
                    IslandView(model: island).shadow(color:.black.opacity(0.45), radius:24, y:14)
                }.padding(.horizontal, 78)
            }
            .foregroundStyle(.white)
            .frame(width: 1096, height: 456)
            .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
        }
    }

    static func save<V: View>(_ view: V, to dest: URL, scheme: ColorScheme = .dark) throws {
        NSApp.appearance = NSAppearance(named:scheme == .light ? .aqua : .darkAqua)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme))
        let frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSApp.appearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.07)
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: frame) else { throw CocoaError(.fileWriteUnknown) }
        window.effectiveAppearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in:frame,to:bitmap) }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: dest)
    }
}
#endif
