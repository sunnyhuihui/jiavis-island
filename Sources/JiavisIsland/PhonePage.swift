import SwiftUI
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers
import IslandCore

struct PhonePage: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var hub: PhoneHub
    @ObservedObject var watch: WatchHub
    @State private var importing = false
    @State private var confirmingAccess = false
    @State private var fullAccess = true
    @State private var confirmingRevoke = false
    @State private var failed = false
    @State private var pasteboardRevision: Int?
    @State private var confirmingCopy = false

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            card {
                HStack(spacing:12) {
                    Mascot(book:model.artwork,size:46,active:hub.paired && model.animate)
                    VStack(alignment:.leading,spacing:4) {
                        Text("随身工作台").font(.headline)
                        Text(hub.status.isEmpty ? (hub.configured ? "中继已就绪，等待配对" : "尚未配置中继") : hub.status)
                            .font(.callout).foregroundStyle(hub.paired ? Color.jade : Color.muted)
                    }
                    Spacer()
                    if hub.paired || hub.hasRememberedPair {
                        Button("断开并撤销",role:.destructive) { confirmingRevoke = true }
                            .disabled(hub.readingPair || hub.revoking || (watch.link != .phone && watch.link != .off))
                            .alert("撤销 iPhone 和随行手表的配对？",isPresented:$confirmingRevoke) {
                                Button("取消",role:.cancel) {}
                                Button("撤销配对",role:.destructive) { hub.revoke() }
                            } message: { Text("这台设备的授权也会清除。再次连接需要重新扫码。") }
                    } else if watch.link == .phone {
                        Button("取消") { watch.disconnect() }
                    }
                }
                if model.hideProjects {
                    hint("隐私模式已开启。请先在工作台设置中关闭隐藏项目信息。")
                } else if watch.link == .off {
                    hint("手机扫码连接 Mac，随行手表通过这台 iPhone 获取进行中、历史任务和审批。")
                    if !hub.hasRememberedPair {
                        Toggle("记住配对与权限",isOn:$hub.remember)
                        Toggle("开启全部可用的工作台权限",isOn:$fullAccess)
                        hint(fullAccess ? "扫码后允许查看任务、对话和附件，发起、继续和停止任务，使用快捷方式和手动审批。Agent 可能修改项目并消耗额度。请仅用自己的手机扫码。"
                                        : "扫码后仅同步匿名任务状态。稍后可在此逐项授权。")
                    }
                    HStack {
                        Button("导入连接资料…") { importing = true }
                            .disabled(hub.revoking || hub.readingPair || hub.hasRememberedPair)
                        Spacer()
                        if hub.hasRememberedPair {
                            Button("恢复原配对") { hub.restore() }.disabled(!hub.configured || hub.revoking || hub.readingPair)
                        } else {
                            Button(fullAccess ? "同意并生成配对码" : "生成配对码") {
                                hub.start(granting:fullAccess ? .workbench : PhoneAccess())
                            }.buttonStyle(.borderedProminent).disabled(!hub.configured || hub.revoking || hub.readingPair)
                        }
                    }
                    .disabled(hub.readingPair)
                    if failed { Text("无法读取资料，请选择这台 Mac 的中继配置文件。").foregroundStyle(Color.amber) }
                } else if watch.link != .phone {
                    hint("当前已连接独立手表。请先从 Apple Watch 页断开，再配对手机。")
                } else if let code = hub.invite {
                    HStack(spacing:15) {
                        if let image = Self.qr(code) {
                            Image(nsImage:image).resizable().interpolation(.none).scaledToFit()
                                .frame(width:262,height:262).padding(12).background(Color.white,in:RoundedRectangle(cornerRadius:14))
                                .accessibilityLabel("一次性配对二维码").privacySensitive()
                        }
                        VStack(alignment:.leading,spacing:8) {
                            Text("打开手机上的 Jarvis").font(.headline)
                            hint("点击「扫描配对码」，对准左侧。仅供自己的设备扫描，请勿分享截图。")
                            Text(hub.expires,style:.timer).font(.title3.monospacedDigit()).foregroundStyle(Color.jade)
                            Button(pasteboardRevision == nil ? "复制配对资料…" : "已复制，再次复制…") { confirmingCopy = true }
                                .alert("复制一次性配对资料？",isPresented:$confirmingCopy) {
                                    Button("取消",role:.cancel) {}
                                    Button("复制") { copyInvitation(code) }
                                } message: {
                                    Text("资料含本次连接密钥。仅在自己的 iPhone「连接帮助」中粘贴。配对或过期后将清除本次复制。")
                                }
                        }
                    }
                } else if hub.paired {
                    hint(hub.push ? "Apple 推送已登记。提醒展示由设备通知设置决定。" : "打开手机 App 即可同步。后台推送尚未登记。")
                    HStack {
                        if !hub.issueTasks || !hub.previewFiles || !hub.turnControl || !hub.openShortcuts || (model.interactive && !watch.replies) {
                            Button(hub.remember ? "全部授权并记住…" : "启用随身工作台…") { confirmingAccess = true }
                                .buttonStyle(.borderedProminent)
                                .alert("授权当前 iPhone？",isPresented:$confirmingAccess) {
                                    Button("取消",role:.cancel) {}
                                    Button(hub.remember ? "授权并记住" : "仅本次启用") {
                                        var access = PhoneAccess.workbench
                                        access.completionAlerts = watch.completionAlerts
                                        access.errorAlerts = watch.errorAlerts
                                        hub.applyAccess(access)
                                    }
                                } message: {
                                    Text("允许查看会话和附件，发起、继续、指引和停止任务，使用快捷方式并手动审批安全范围内的请求。Agent 可能修改文件并消耗额度。不会自动批准操作。")
                                }
                        }
                        Button("发送测试提醒") { watch.test() }
                    }
                }
            }
            if hub.paired {
                card {
                    Text(hub.remember ? "这台 iPhone 与随行手表的权限" : "本次连接权限").font(.headline)
                    Toggle("显示项目和任务标题",isOn:$watch.includeProject)
                    Toggle("打开详情时实时同步对话",isOn:$hub.readMessages).disabled(!watch.includeProject)
                    Toggle("允许按需预览图片、PDF 和文本",isOn:$hub.previewFiles).disabled(!hub.readMessages)
                    Toggle("允许发起和继续 Agent 任务",isOn:$hub.issueTasks).disabled(!hub.readMessages)
                    if hub.issueTasks {
                        let agents = TaskAgent.allCases.filter { model.runs.clients[$0] != nil }.map(\.rawValue)
                        hint(agents.isEmpty ? "未找到支持的本机客户端。" : "检测到 " + agents.joined(separator:"、") + "。可在最近项目及文稿中的 Jarvis Tasks 发起任务，可能修改文件并消耗额度。")
                    }
                    Toggle("允许一次或拒绝安全范围内的请求",isOn:$watch.replies)
                        .disabled(!watch.includeProject || !model.interactive)
                    if !model.interactive { hint("如需审批，请先在「接入 Agent」启用对应 Hook 和「在刘海确认与回复」。") }
                    Toggle("给当前会话发指引或请求停止",isOn:$hub.turnControl).disabled(!watch.includeProject)
                    Toggle("使用已绑定的应用、网页与暂存引用",isOn:$hub.openShortcuts)
                    hint("快捷方式只同步名称，暂存引用在 Mac 访达中定位。附件预览仅在打开会话时按需发送。")
                    Divider()
                    Label(hub.remember ? "已记住配对与权限，重启和升级后自动恢复" : "仅本次连接，退出后不保留授权",
                          systemImage:hub.remember ? "checkmark.shield" : "clock")
                        .font(.callout).foregroundStyle(hub.remember ? Color.jade : Color.muted)
                }
                .disabled(model.hideProjects || hub.revoking || hub.readingPair)
                hint("手表只接收任务摘要和提醒。密钥仅保存在设备钥匙串，权限调整立即保存。「断开并撤销」会清除这次配对和授权。")
            }
        }
        .toggleStyle(.switch)
        .onChange(of:hub.invite) { _ in clearCopiedInvitation() }
        .onDisappear { clearCopiedInvitation() }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do { try hub.install(url); failed = false } catch { failed = true }
        }
    }

    private func copyInvitation(_ code: String) {
        guard hub.invite == code, Date() < hub.expires else { return }
        let board = NSPasteboard.general
        let item = NSPasteboardItem()
        item.setData(Data(),forType:.init("org.nspasteboard.ConcealedType"))
        item.setData(Data(),forType:.init("org.nspasteboard.TransientType"))
        item.setString(code,forType:.string)
        board.clearContents()
        if board.writeObjects([item]) { pasteboardRevision = board.changeCount }
    }

    private func clearCopiedInvitation() {
        if let pasteboardRevision, NSPasteboard.general.changeCount == pasteboardRevision {
            NSPasteboard.general.clearContents()
        }
        pasteboardRevision = nil
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
    }
    private func card<Content:View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment:.leading,spacing:12,content:content).frame(maxWidth:.infinity,alignment:.leading)
            .padding(15).background(Color.surface,in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(Color.line))
    }
    private static let qrContext = CIContext(options:[.cacheIntermediates:false])
    static func qr(_ value: String) -> NSImage? {
        let code = CIFilter.qrCodeGenerator()
        code.message = Data(value.utf8)
        code.correctionLevel = "M"
        guard let output = code.outputImage?.transformed(by:CGAffineTransform(scaleX:5,y:5)),
              let raster = qrContext.createCGImage(output,from:output.extent) else { return nil }
        return NSImage(cgImage:raster,size:output.extent.size)
    }
}
