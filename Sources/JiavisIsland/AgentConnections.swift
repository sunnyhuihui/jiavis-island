import AppKit
import SwiftUI
import IslandCore

extension Preferences {
    func changeSources(_ edit: (inout AgentSources) -> Void) {
        var next = sources
        edit(&next)
        let paths = LocalAgent.allCases.map { next.directory($0,home:home).resolvingSymlinksInPath().path }
        guard Set(paths).count == paths.count, !paths.contains("/"), !paths.contains(home.path) else {
            feedback = "请选择各自的会话目录，不能重复或指向个人主目录。"
            return
        }
        do {
            try next.save(root:bridge.root)
            sources = next
            sourcesChanged(next)
            feedback = ""
        } catch { showError(error) }
    }

    func chooseDirectory(_ source: LocalAgent) {
        let panel = NSOpenPanel()
        panel.title = "配置 " + source.title
        panel.message = "请选择 \(source.folderName) 会话目录，或包含它的上级目录。"
        panel.prompt = "使用此目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = sources.directory(source,home:home)
        if panel.runModal() == .OK, let url = panel.url {
            changeSources { $0.select(source,folder:url.resolvingSymlinksInPath()) }
        }
    }

    func toggleOpenCode(_ version: OpenCodeInstaller.Version) {
        let adding = openCodeVersion == nil
        let alert = NSAlert()
        alert.messageText = adding ? "安装 OpenCode \(version.rawValue) 插件？" : "移除 OpenCode 插件？"
        alert.informativeText = "仅操作 ~/.config/opencode/plugins/jiavis-island.js，保留其他文件。请先检查是否手动装过同名插件。"
        alert.addButton(withTitle:adding ? "安装" : "移除")
        alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            if adding { try openCode.install(version) } else { try openCode.remove() }
            openCodeVersion = openCode.installed
            feedback = "已更新插件，重启 OpenCode 后生效。"
        } catch { showError(error) }
    }
}

struct AgentConnections: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var model: IslandModel
    var openGuide: () -> Void
    @State private var mode = 0
    @State private var version = OpenCodeInstaller.Version.v2

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Picker("接入方式",selection:$mode) {
                Text("本地会话").tag(0)
                Text("客户端 Hook").tag(1)
                Text("模型接入").tag(2)
                Text("插件与脚本").tag(3)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.regular)
            if mode == 0 {
                card {
                    ForEach(LocalAgent.allCases) { source in
                        if source != .codex { Divider() }
                        sourceRow(source)
                    }
                }
                caption("只读近 24 小时的会话。反重力包含 App、IDE 和 agy，和 Gemini CLI 分开。已安装的 Hook 独立上报。")
            } else if mode == 1 {
                replies
                card {
                    ForEach(HookInstaller.Client.allCases) { client in
                        let enabled = prefs.installed.contains(client)
                        HStack(spacing: 8) {
                            ProviderLogo(book:model.artwork,provider:client.title,size:23)
                            Text(client.title).fontWeight(.medium)
                            Spacer()
                            Text(enabled ? "已配置" : (client == .codex ? "审批" : client == .claude ? "审批与提问" : "任务状态"))
                                .foregroundStyle(Color.muted).font(.system(size:11))
                            Button(enabled ? "移除" : "接入") { prefs.toggle(client) }
                                .accessibilityLabel((enabled ? "移除 " : "接入 ") + client.title)
                        }.frame(height:25).help("~/" + client.file)
                    }
                }
                caption("WorkBuddy 和 CodeBuddy 分别接入。先备份配置，重启客户端后生效。Codex 需在 /hooks 中审阅。已配置不代表已收到事件。")
            } else if mode == 2 {
                adapters
            } else {
                card {
                    HStack {
                        ProviderLogo(book:model.artwork,provider:"OpenCode",size:26)
                        Text("OpenCode").fontWeight(.semibold)
                        Spacer()
                        if let installed = prefs.openCodeVersion {
                            Text(installed.rawValue + " 已安装").foregroundStyle(Color.jade)
                        } else {
                            Picker("版本",selection:$version) {
                                Text("V2").tag(OpenCodeInstaller.Version.v2)
                                Text("V1").tag(OpenCodeInstaller.Version.v1)
                            }.labelsHidden().frame(width: 85)
                        }
                        Button(prefs.openCodeVersion == nil ? "安装插件" : "移除插件") { prefs.toggleOpenCode(version) }
                    }
                    caption("本地插件订阅会话事件，按会话 ID 更新状态。选择与你的 OpenCode 相符的插件版本。")
                    Divider()
                    Text("自定义工作流").fontWeight(.semibold)
                    caption("在构建脚本中调用内置工具，使用同一个 ID 上报 working、waiting、completed 或 failed。")
                    Button("复制示例命令") {
                        let path = prefs.installer.executable.path.replacingOccurrences(of:"'",with:"'\\''")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("'\(path)' emit custom my-task working",forType:.string)
                        prefs.feedback = "已复制到剪贴板。"
                    }
                }
            }
            HStack {
                Button("接入指南",action:openGuide)
                Spacer()
                Button("刷新状态") { model.refresh() }
            }
        }
        .onChange(of:mode) { _ in prefs.feedback = "" }
    }

    private var replies: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Label("在刘海确认与回复",systemImage:"bubble.left.and.bubble.right").fontWeight(.medium)
                Spacer()
                Toggle("在刘海确认与回复",isOn:$model.interactive).labelsHidden().disabled(!model.channelAvailable)
            }
            if !model.channelAvailable {
                caption("本机回复通道未连接。请确认只运行了一份应用，再重新启动。")
            } else if model.hideProjects {
                caption("隐私模式下已暂停回复。请在「工作台」关闭隐私模式后使用。")
            } else {
                caption("仅处理支持回传的请求。超时、关闭或断开时交回客户端。")
            }
        }
    }

    private var adapters: some View {
        VStack(alignment:.leading,spacing:12) {
            replies
            card {
                ForEach(["deepseek","huggingface","gemini"],id:\.self) { key in
                    let name = key == "gemini" ? "Gemini" : Bridge.providers[key]!
                    HStack(spacing:10) {
                        ProviderLogo(book:model.artwork,provider:name,size:29)
                        VStack(alignment:.leading,spacing:3) {
                            Text(name).fontWeight(.semibold)
                            Text(key == "deepseek" ? "OpenAI 兼容接口" :
                                    key == "gemini" ? "Google Gen AI SDK" : "InferenceClient")
                                .font(.system(size:11)).foregroundStyle(Color.muted)
                        }
                        Spacer()
                        Button("复制 Python 示例") { copyAdapter(key) }
                            .accessibilityLabel("复制 \(name) 接入示例")
                    }.frame(height:39)
                    if key != "gemini" { Divider() }
                }
                HStack {
                    Button("导出接入脚本…",action:exportAdapter)
                    Spacer()
                    Text("Python 3 · 使用你已有的客户端").font(.system(size:11)).foregroundStyle(Color.muted)
                }
            }
            caption("把脚本导出到你的项目，按示例包裹已有模型调用。默认只显示状态，无需在此输入密钥。Gemini CLI 还可在「本地会话」接入。")
        }
    }

    private func exportAdapter() {
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = "jiavis_agent.py"
        dialog.title = "导出模型接入脚本到项目目录"
        guard dialog.runModal() == .OK, let dest = dialog.url else { return }
        do {
            let source = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/integrations/jiavis_agent.py")
            try Data(contentsOf:source).write(to:dest,options:.atomic)
            prefs.feedback = "脚本已导出。将示例中的 client 和 model 换为你的客户端和模型。"
        } catch { showError(error) }
    }

    private func copyAdapter(_ provider: String) {
        let call = provider == "gemini" ? "generate(client, model=model, contents=prompt)" :
            "chat(client, model=model, messages=messages)"
        let snippet = """
        # 在已有 Python 脚本中使用。将 jiavis_agent.py 放到同一目录。
        from jiavis_agent import Agent

        with Agent("\(provider)") as task:
            response = task.\(call)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet,forType:.string)
        prefs.feedback = "已复制接入示例。"
    }

    private func sourceRow(_ source: LocalAgent) -> some View {
        let directories = prefs.sources.directories(source,home:prefs.home)
        let directory = directories.first(where:{ FileManager.default.isReadableFile(atPath:$0.path) }) ?? directories[0]
        let count = model.sessions.filter { $0.provider == source.title && $0.origin != "Hook" && $0.origin != "脚本" }.count
        let enabled = !prefs.sources.disabled.contains(source)
        let exists = FileManager.default.isReadableFile(atPath:directory.path)
        let status = enabled ? (count > 0 ? "\(count) 个会话" : exists ? "等待新会话" : "未找到目录") : "已关闭"
        return HStack(spacing:10) {
            ProviderLogo(book:model.artwork,provider:source.title,size:30)
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:7) {
                    Text(source == .antigravity ? "Antigravity · 反重力" : source.title).fontWeight(.semibold)
                    Text(status).font(.system(size:11)).foregroundStyle(enabled && count > 0 ? Color.jade : Color.muted)
                }
                Text(directories.count > 1 ? "App · IDE · agy 命令行" : (directory.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size:11)).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.muted)
                    .help(directories.map(\.path).joined(separator:"\n"))
            }
            Spacer(minLength:4)
            if prefs.sources.folders[source.rawValue] != nil {
                IconButton("arrow.uturn.backward", "恢复默认目录") { prefs.changeSources { $0.select(source,folder:nil) } }
            }
            IconButton("folder", "选择 \(source.title) 会话目录") { prefs.chooseDirectory(source) }
            Toggle(source.title + " 本地会话",isOn:Binding(get:{ enabled },set:{ isOn in
                prefs.changeSources { settings in
                    if isOn { settings.disabled.remove(source) } else { settings.disabled.insert(source) }
                }
            })).labelsHidden()
        }.frame(height:44)
    }

    private func card<Content:View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment:.leading,spacing:12,content:content)
            .padding(15).background(Color.surface,in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(Color.line))
    }

    private func caption(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.muted).font(.system(size:12)).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
    }
}
