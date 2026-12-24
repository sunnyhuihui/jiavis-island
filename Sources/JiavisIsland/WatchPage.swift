import SwiftUI
import IslandCore

struct WatchPage: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var hub: WatchHub
    var agents: () -> Void
    @State private var addresses = [String]()
    @State private var selected = ""

    private var connection: String {
        switch hub.link {
        case .off: return "尚未连接"
        case .starting: return "正在准备…"
        case .waiting: return "等待 Apple Watch"
        case .compare: return "核对两端数字"
        case .nearby: return "已连接 · 同网"
        case .cloud: return "已连接 · iCloud"
        case .phone: return "通过 iPhone 连接"
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            block {
                HStack(spacing:12) {
                    Mascot(book:model.artwork,size:40,active:hub.active && model.animate)
                    VStack(alignment:.leading,spacing:3) {
                        Text("Jarvis 腕上提醒").font(.headline)
                        Text(connection).foregroundStyle(hub.active ? Color.jade : Color.muted)
                    }
                    Spacer()
                    if hub.active { Button("发送测试提醒") { hub.test() } }
                    if hub.link != .off && hub.link != .phone {
                        Button(hub.active ? "断开" : "取消") { hub.disconnect() }
                    }
                }
                if model.hideProjects {
                    caption("工作台已隐藏项目信息。关闭这一隐私选项后才能连接手表。",.amber)
                } else {
                    switch hub.link {
                    case .off:
                        if WatchListener.supported {
                            HStack {
                                if !addresses.isEmpty {
                                    Picker("本机地址",selection:$selected) {
                                        ForEach(addresses,id:\.self) { Text($0).tag($0) }
                                    }.fixedSize()
                                } else { Text("未找到可用的局域网地址").foregroundStyle(Color.amber) }
                                Button { refresh() } label: { Image(systemName:"arrow.clockwise") }.help("刷新网卡")
                                Spacer()
                                Button("开始同网配对") { hub.startNearby(selected) }
                                    .buttonStyle(.borderedProminent).disabled(!addresses.contains(selected))
                            }
                            caption("打开手表上的 Jarvis → 连接 Mac，输入上方地址。两端需在同一可信网络。配对窗口 2 分钟，连接最长 8 小时。")
                        } else { caption("同网配对需要 macOS 15 和使用 Xcode 16 或更新版本构建的应用。") }
                        if WatchCloud.available {
                            Button("连接 iCloud 私有数据库") { hub.startCloud() }
                            caption("仅适用于同一 Apple 账户。已连接的手表可收到后台通知和短时审批卡片。")
                        }
                    case .waiting:
                        HStack {
                            Text(hub.address).font(.system(.title2,design:.monospaced)).textSelection(.enabled)
                            Spacer()
                            Text(hub.expires,style:.timer).monospacedDigit().foregroundStyle(Color.amber)
                        }
                        caption("在手表上输入这个地址，按「配对」。")
                    case .compare(let code):
                        HStack {
                            Text(code).font(.system(.title,design:.rounded,weight:.bold)).monospacedDigit()
                            Spacer()
                            Button("不一致，拒绝") { hub.disconnect("已拒绝本次配对。") }
                            Button("一致，允许连接") { hub.confirm() }.buttonStyle(.borderedProminent)
                        }
                        caption("必须与手表上的 8 位数字完全一致。没有主动配对时请拒绝。",.amber)
                    case .starting: ProgressView().controlSize(.small)
                    case .nearby:
                        caption("手表打开 Jarvis 时刷新，连接将在 \(hub.expires.formatted(date:.omitted,time:.shortened)) 结束。Mac 退出或切换网络后请重新配对。")
                    case .phone: caption("抬腕打开「Jarvis 随行」可查看进行中和历史任务、处理审批。配对与权限在「iPhone」页管理。")
                    case .cloud: caption("使用个人 iCloud 私有数据库。推送可能延迟，过期后只能回到 Mac 处理。")
                    }
                }
                if !hub.status.isEmpty { caption(hub.status,.jade) }
            }
            block {
                HStack {
                    Text("同步内容").font(.headline)
                    Spacer()
                    Text("请求始终提醒").font(.caption).foregroundStyle(Color.muted)
                }
                HStack {
                    Toggle("任务完成",isOn:$hub.completionAlerts)
                    Spacer()
                    Toggle("任务出错",isOn:$hub.errorAlerts)
                }
                Divider()
                Toggle("显示项目名",isOn:$hub.includeProject)
                    .disabled(hub.link != .off)
                    .onChange(of:hub.includeProject) { value in if !value { hub.replies = false } }
                Toggle("在手表上允许一次或拒绝",isOn:$hub.replies)
                    .disabled(hub.link != .off || !hub.includeProject || !model.interactive)
                if !model.interactive {
                    HStack {
                        caption("如需回复，先启用对应 Hook 和「在刘海确认与回复」。")
                        Spacer()
                        Button("接入 Agent",action:agents)
                    }
                } else if !hub.includeProject {
                    caption("要在表上确认，请先开启项目名，便于区分同一 Agent 的不同任务。")
                }
                caption("只允许核对项目中的普通文档和指定查询命令。其他操作回 Mac 处理。连接前可更改回复选项。")
            }
            if hub.link == .phone {
                caption("手机通过蓝牙或网络中转。后台提醒取决于手机与手表的通知设置，打开手表可主动刷新。")
            } else {
                caption(WatchCloud.available ? "同网模式只在前台刷新。iCloud 模式支持系统推送。" :
                        "此本地版在手表前台刷新，稍后提醒由手表定时发送。后台任务推送需要两端使用已配置 iCloud 的签名版。")
            }
        }
        .onAppear(perform:refresh)
    }

    private func refresh() {
        #if DEBUG
        if CommandLine.arguments.contains("--render") {
            addresses = ["192.168.1.36"]
            selected = addresses[0]
            return
        }
        #endif
        addresses = WatchListener.addresses
        selected = addresses.first ?? ""
    }

    private func caption(_ string: String, _ color: Color = .muted) -> some View {
        Text(string).font(.system(size:12)).foregroundStyle(color).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
    }

    private func block<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment:.leading,spacing:12,content:content).frame(maxWidth:.infinity,alignment:.leading)
            .padding(15).background(Color.surface,in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(Color.line))
    }
}
