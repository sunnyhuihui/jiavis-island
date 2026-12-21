import SwiftUI
import WatchKit

struct ConnectView: View {
    @ObservedObject var store: WatchStore
    let page: WatchStore.Page
    @State private var date: Date?
    @State private var message = ""
    @State private var scheduling = false

    var body: some View {
        ScrollView {
            VStack(spacing:8) {
                switch page {
                case .connect: connect
                case .address: keypad
                case .reminders: reminders
                }
            }.padding(.horizontal,3)
        }
        .navigationTitle(page == .reminders ? "提醒" : page == .address ? "地址" : "连接")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(store.busy)
    }

    private var connect: some View {
        Group {
            Text("Mac 端打开「设置 → Apple Watch」，开始同网配对。").font(.footnote).foregroundStyle(.secondary)
            Button("输入 Mac 地址") { store.note = ""; store.path.append(.address) }
                .accessibilityIdentifier("enterIP").buttonStyle(.borderedProminent).tint(.mint).foregroundStyle(.black)
            Text("同一 Wi-Fi 下，打开表上 App 时刷新。").font(.caption).foregroundStyle(.secondary)
            if WristCloudStore.configured {
                Divider()
                Text("iCloud 提醒").font(.headline)
                Text("两端使用同一 Apple 账户，可在后台收到通知。只同步提醒和短时审批信息。").font(.caption)
                Button("连接 iCloud") { Task { await store.connectCloud() } }.disabled(store.busy)
                if store.busy { ProgressView() }
            }
            if !store.note.isEmpty { Text(store.note).font(.caption).foregroundStyle(.orange) }
        }
    }

    private var keypad: some View {
        VStack(spacing:3) {
            Text(store.address.isEmpty ? "Mac 的局域网 IP" : store.address)
                .font(.system(.body,design:.rounded,weight:.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.68).foregroundStyle(.mint)
                .privacySensitive().accessibilityIdentifier("ip")
            if !store.note.isEmpty { Text(store.note).font(.caption2).foregroundStyle(.orange) }
            ForEach(["123","456","789",".0⌫"],id:\.self) { keys in
                HStack(spacing:4) {
                    ForEach(keys.map(String.init),id:\.self) { digit in
                        Button {
                            if digit == "⌫" { if !store.address.isEmpty { store.address.removeLast() } }
                            else if store.address.count < 15 { store.address += digit }
                            store.note = ""
                        } label: {
                            Text(digit).frame(maxWidth:.infinity,minHeight:29)
                                .background(.white.opacity(0.14),in:Capsule()).contentShape(Capsule())
                        }.buttonStyle(.plain).accessibilityLabel(digit == "⌫" ? "退格" : digit)
                    }
                }
            }
            Button {
                Task { await store.pair() }
            } label: {
                if store.busy { ProgressView().controlSize(.small) } else { Text("配对") }
            }.buttonStyle(.borderedProminent).tint(.mint).foregroundStyle(.black)
                .disabled(!NearbyWatch.isPrivate(store.address)).accessibilityIdentifier("pair")
            Button("清空") { store.address = ""; store.note = "" }.controlSize(.mini)
        }.disabled(store.busy)
    }

    private var reminders: some View {
        Group {
            if let date {
                Text("下次提醒").font(.caption).foregroundStyle(.secondary)
                Text(date,style:.time).font(.title2).foregroundStyle(.mint)
                Button("取消提醒",role:.destructive) {
                    WatchAlerts.cancelReminder()
                    self.date = nil
                    message = "已取消"
                }.accessibilityIdentifier("cancelReminder")
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.mint) }
            if WKInterfaceDevice.current().screenBounds.width >= 180 {
                Text("提醒我查看任务").font(.headline)
            }
            VStack(spacing:6) {
                ForEach([5,15,30],id:\.self) { minutes in
                    Button { schedule(minutes * 60) } label: {
                        Text("\(minutes) 分钟后").font(.body.weight(.medium))
                            .frame(maxWidth:.infinity,minHeight:40)
                            .background(.mint.opacity(0.22),in:Capsule()).foregroundStyle(.mint)
                            .contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityIdentifier("after\(minutes)")
                }
            }
            Button("10 秒测试") { schedule(10) }.controlSize(.small).accessibilityIdentifier("testReminder")
            Text("只保留最近设置的一次。提醒不会延长审批时限。").font(.caption2).foregroundStyle(.secondary)
        }.disabled(scheduling)
        .task { date = await WatchAlerts.scheduled() }
        .onReceive(NotificationCenter.default.publisher(for:.refreshReminder)) { _ in
            date = nil
            message = "提醒已送达"
        }
    }

    private func schedule(_ seconds: Int) {
        guard !scheduling else { return }
        scheduling = true
        Task {
            defer { scheduling = false }
            do {
                try await WatchAlerts.remind(in:TimeInterval(seconds))
                date = await WatchAlerts.scheduled()
                message = "已设置"
            } catch {
                message = "请在系统设置中允许 Jarvis 通知。"
            }
        }
    }
}
