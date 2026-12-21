import SwiftUI
import AppKit
import IslandCore

extension IslandModel {
    func openHistory() {
        locked = true
        showingHistory = true
        loadingHistory = true
        historyGeneration &+= 1
        let token = historyGeneration
        do { try library.pruneHistory() } catch { report("暂时无法清理过期记录") }
        let refs = library.history
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let valid = refs.filter { $0.available }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.historyGeneration == token else { return }
                self.recent = valid
                self.loadingHistory = false
            }
        }
    }

    func closeHistory() {
        historyGeneration &+= 1
        showingHistory = false
        recent = []
        loadingHistory = false
    }

    func forgetHistory(_ url: URL?) {
        do {
            try library.forget(url)
            recent.removeAll { url == nil || $0.location == url }
        } catch { report("未能更新暂存历史") }
    }
}

struct RecentShelf: View {
    @ObservedObject var model: IslandModel
    @State private var query = ""
    private var matches: [ShelfReference] {
        let q = query.trimmingCharacters(in:.whitespaces)
        return q.isEmpty ? model.recent : model.recent.filter { address($0.location).localizedCaseInsensitiveContains(q) }
    }

    private func address(_ url: URL) -> String {
        url.isFileURL ? (url.path as NSString).abbreviatingWithTildeInPath : url.absoluteString.removingPercentEncoding ?? url.absoluteString
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Button { model.closeHistory() } label: {
                    Label("历史暂存",systemImage:"chevron.left").fontWeight(.semibold)
                }.buttonStyle(.plain).help("返回暂存区")
                HStack(spacing:6) {
                    Image(systemName:"magnifyingglass").foregroundStyle(Color.muted)
                    TextField("搜索名称、路径或网址",text:$query).textFieldStyle(.plain)
                        .onExitCommand { if query.isEmpty { model.closeHistory() } else { query = "" } }
                    if !query.isEmpty { IconButton("xmark.circle.fill","清除搜索",size:19) { query = "" } }
                }.padding(.horizontal,10).frame(height:30).background(Color.wash,in:Capsule())
            }.padding(.horizontal,19).frame(height:49)
            if model.loadingHistory {
                ProgressView().controlSize(.small).frame(maxHeight:.infinity)
            } else if matches.isEmpty {
                VStack(spacing:9) {
                    Image(systemName:"clock.arrow.circlepath").font(.system(size:27)).foregroundStyle(Color.lavender)
                    Text(model.library.historyError ? "历史记录无法读取" : query.isEmpty ? "暂无可用的历史引用" : "没有匹配的地址")
                    Text("保留最近 30 天的地址，自动跳过已失效的本地路径").font(.system(size:11)).foregroundStyle(Color.muted)
                }.frame(maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:3) {
                        ForEach(matches) { ref in row(ref) }
                    }.padding(.horizontal,16)
                }
            }
            Divider().overlay(Color.line).padding(.horizontal,20)
            HStack {
                Text("近 30 天 · \(matches.count) 条可用引用")
                Spacer()
                Button("清空历史") {
                    let alert = NSAlert()
                    alert.messageText = "清空所有历史地址？"
                    alert.informativeText = "当前暂存区、原文件和键位绑定会保留。"
                    alert.addButton(withTitle:"取消")
                    alert.addButton(withTitle:"清空历史")
                    model.busy = true
                    defer { model.busy = false }
                    activate()
                    if alert.runModal() == .alertSecondButtonReturn { model.forgetHistory(nil) }
                }.buttonStyle(.plain).disabled(model.library.history.isEmpty && !model.library.historyError)
            }.font(.system(size:12)).foregroundStyle(Color.muted).padding(.horizontal,22).frame(height:40)
        }
    }

    private func row(_ ref: ShelfReference) -> some View {
        let url = ref.location
        let label = url.isFileURL ? url.lastPathComponent : (url.host ?? url.absoluteString)
        return HStack(spacing:8) {
            Button {
                do { try openTarget(ref.target()) }
                catch { model.report("引用已失效"); model.openHistory() }
            } label: {
                HStack(spacing:10) {
                    Image(systemName:url.isFileURL ? "doc.on.doc" : "globe").foregroundStyle(Color.lavender)
                        .frame(width:30,height:30).background(Color.lavender.opacity(0.11),in:RoundedRectangle(cornerRadius:9))
                    VStack(alignment:.leading,spacing:4) {
                        Text(label).font(.system(size:13,weight:.medium))
                        Text(address(url)).font(.system(size:11)).foregroundStyle(Color.muted)
                    }.truncationMode(.middle).lineLimit(1)
                    Spacer(minLength:3)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(address(url))
            Text(ref.date,format:.dateTime.month(.twoDigits).day(.twoDigits))
                .font(.system(size:11)).monospacedDigit().foregroundStyle(Color.muted)
            IconButton("arrow.uturn.backward.circle","重新暂存 " + label,tint:.lavender) {
                do { model.add(try ref.target()) }
                catch { model.report("引用已失效");model.openHistory() }
            }
            IconButton("xmark","忘记历史引用 " + label) { model.forgetHistory(url) }
        }.frame(height:49).padding(.horizontal,5)
    }
}
