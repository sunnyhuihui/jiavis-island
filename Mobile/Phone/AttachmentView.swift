import SwiftUI

struct ConversationLine: View {
    let line: MobileLine
    let agent: String
    let files: Bool
    let open: (MobileAsset) -> Void

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:6) {
                Text(line.fromUser ? "我" : agent).font(.subheadline.bold()).foregroundStyle(Color.jarvis)
                if let date = line.date { Text(date,style:.time).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Spacer()
                if !line.text.isEmpty {
                    Button {
                        UIPasteboard.general.setItems([["public.utf8-plain-text":line.text]],
                            options:[.localOnly:true,.expirationDate:Date()+120])
                    } label: { Image(systemName:"doc.on.doc").font(.footnote).foregroundStyle(.secondary) }
                        .accessibilityLabel("复制消息")
                }
            }
            if !line.text.isEmpty { MessageText(content:line.text).equatable() }
            ForEach(line.assets ?? []) { asset in
                if asset.kind == .web, let url = asset.web, ["https","http"].contains(url.scheme?.lowercased() ?? "") {
                    Link(destination:url) { card(asset,icon:"safari",hint:url.host ?? "用浏览器打开") }
                } else {
                    Button { open(asset) } label: {
                        switch asset.kind {
                        case .image: card(asset,icon:"photo",hint:"查看图片")
                        case .document: card(asset,icon:"doc.richtext",hint:"查看 PDF")
                        case .text: card(asset,icon:"doc.text",hint:"阅读文本")
                        default: card(asset,icon:"lock",hint:files ? "请在 Mac 查看" : "需在 Mac 允许预览")
                        }
                    }.disabled(asset.kind == .unavailable).accessibilityIdentifier("asset-" + asset.kind.rawValue)
                }
            }
        }.padding(15).background(line.fromUser ? Color.jarvis.opacity(0.085) : Color.tile,in:RoundedRectangle(cornerRadius:19))
            .environment(\.openURL,OpenURLAction { url in
                ["https","http"].contains(url.scheme?.lowercased() ?? "") && url.user == nil && url.password == nil ? .systemAction : .discarded
            })
    }

    private func card(_ item: MobileAsset, icon: String, hint: String) -> some View {
        HStack(spacing:12) {
            Image(systemName:icon).font(.title3).frame(width:28)
            VStack(alignment:.leading,spacing:4) {
                Text(item.name).foregroundStyle(.primary).font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName:"arrow.up.right").font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }.padding(12).background(Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:13))
    }
}

private struct MessageText: View, Equatable {
    let content: String
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            ForEach(Array(content.components(separatedBy:"\n\n").enumerated()),id:\.offset) { _,part in
                if part.hasPrefix("~~~") {
                    ScrollView(.horizontal) {
                        Text(part.components(separatedBy:"\n").dropFirst().filter { $0 != "~~~" }.joined(separator:"\n"))
                            .font(.system(.callout,design:.monospaced)).padding(12)
                    }.background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:11))
                } else if part == "---" {
                    Divider()
                } else {
                    let title = part.hasPrefix("#")
                    let raw = title ? String(part.drop(while:{ $0 == "#" || $0 == " " })) : part
                    let value = (try? AttributedString(markdown:raw,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(raw)
                    Text(value).font(title ? .headline : .body).lineSpacing(4)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }
            }
        }.textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
    }
}

struct AttachmentView: View {
    @ObservedObject var store: MobileStore
    let asset: MobileAsset
    @Environment(\.dismiss) private var dismiss
    @State private var preview: MobilePreview?
    @State private var page = 0
    @State private var attempt = 0
    @State private var problem = ""

    var body: some View {
        NavigationStack {
            Group {
                if let preview, preview.id == asset.id, preview.page == page {
                    if let bytes = preview.image, let image = UIImage(data:bytes) {
                        ZoomPicture(image:image).id(page).accessibilityIdentifier("imagePreview")
                    } else if let text = preview.text {
                        ScrollView {
                            Text(text).frame(maxWidth:.infinity,alignment:.leading).font(.body).lineSpacing(5)
                                .textSelection(.enabled).padding(18).accessibilityIdentifier("textPreview")
                        }.id(page)
                    }
                } else if !problem.isEmpty {
                    ContentUnavailableView {
                        Label("无法预览",systemImage:"doc.badge.ellipsis")
                    } description: { Text(problem) } actions: {
                        Button("重试") { attempt += 1 }
                    }
                } else {
                    ProgressView("从 Mac 获取预览…")
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.paper)
            .navigationTitle(asset.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() }.accessibilityIdentifier("closePreview") }
            }
            .safeAreaInset(edge:.bottom) {
                if let total = preview?.count, total > 1 {
                    HStack {
                        Button("上一页") { page -= 1 }.disabled(page == 0 || preview?.page != page)
                        Spacer()
                        Text("\(page + 1) / \(total)").font(.callout.monospacedDigit())
                        Spacer()
                        Button("下一页") { page += 1 }.disabled(page + 1 >= total || preview?.page != page)
                    }.padding(16).background(.bar)
                }
            }
            .task(id:"\(page)-\(attempt)") {
                problem = ""
                let request = MobileAction(.preview,target:asset.id,page:page)
                let reply = await store.runAction(request,announce:false)
                guard !Task.isCancelled else { return }
                guard reply.ok else { problem = reply.message; return }
                for _ in 0..<8 {
                    if let result = store.frame?.preview, result.id == asset.id, result.page == request.page {
                        preview = result
                        return
                    }
                    try? await Task.sleep(for:.milliseconds(360))
                    if Task.isCancelled { return }
                    await store.refresh()
                }
                problem = "预览已过期，请重试。"
            }
        }
    }
}

private struct ZoomPicture: UIViewRepresentable {
    let image: UIImage
    final class Coordinator: NSObject, UIScrollViewDelegate {
        let photo = UIImageView()
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIScrollView {
        let view = UIScrollView()
        view.minimumZoomScale = 1
        view.maximumZoomScale = 6
        view.delegate = context.coordinator
        let photo = context.coordinator.photo
        photo.image = image
        photo.isAccessibilityElement = true
        photo.accessibilityIdentifier = "attachmentImage"
        photo.accessibilityLabel = "图片预览，可双指缩放"
        photo.frame = view.bounds
        photo.contentMode = .scaleAspectFit
        photo.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        view.addSubview(photo)
        return view
    }
    func updateUIView(_ view: UIScrollView, context: Context) {}
}
