import AppKit
import SwiftUI
import ImageIO
import IslandCore

/// Renders public message content only. Navigation is opt-in, never a side effect
/// of parsing a conversation. No HTML document executes inside the notch.
struct MessageBody: View, Equatable {
    static func ==(lhs: Self, rhs: Self) -> Bool {
        lhs.step == rhs.step && lhs.cwd == rhs.cwd && lhs.model === rhs.model
    }
    let step: SessionStep
    let cwd: String?
    let model: IslandModel

    var body: some View {
        let blocks = MessageDocument(step,cwd:cwd).blocks
        VStack(alignment:.leading,spacing:8) {
            ForEach(Array(blocks.enumerated()),id:\.offset) { _,block in
                render(block)
            }
        }
        .font(.system(size:13)).lineSpacing(3)
        .frame(maxWidth:.infinity,alignment:.leading)
        .environment(\.openURL,OpenURLAction { url in
            guard let web = MessageDocument.url(url.absoluteString,cwd:nil), !web.isFileURL else { return .discarded }
            return .systemAction(web)
        })
        .contextMenu {
            if !step.text.isEmpty { Button("复制消息") { copyMessage(step.text) } }
        }
    }

    private func inline(_ value: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax:.inlineOnlyPreservingWhitespace,
                                                              failurePolicy:.returnPartiallyParsedIfPossible)
        if let parsed = try? AttributedString(markdown:value,options:options) { return Text(parsed) }
        return Text(verbatim:value)
    }

    @ViewBuilder private func render(_ block: MessageDocument.Block) -> some View {
        switch block {
        case .paragraph(let line):
            inline(line).fixedSize(horizontal:false,vertical:true).textSelection(.enabled).tint(.ocean)
        case .heading(let level,let title):
            inline(title).font(.system(size:level == 1 ? 18 : level == 2 ? 16 : 14,weight:.semibold))
                .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
        case .quote(let line):
            inline(line).foregroundStyle(Color.muted).textSelection(.enabled).padding(.leading,11)
                .overlay(alignment:.leading) { Capsule().fill(Color.jade.opacity(0.56)).frame(width:3) }
        case .separator: Divider().overlay(Color.line)
        case .table(let rows):
            let columns = max(1,rows.map(\.count).max() ?? 1)
            let minWidth = min(180, max(52,400 / CGFloat(columns) - 12))
            ScrollView(.horizontal,showsIndicators:false) {
                Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:7) {
                    ForEach(rows.indices,id:\.self) { i in
                        GridRow {
                            ForEach(rows[i].indices,id:\.self) { j in
                                inline(rows[i][j]).fontWeight(i == 0 ? .semibold : .regular)
                                    .frame(minWidth:minWidth,maxWidth:206,alignment:.leading).fixedSize(horizontal:false,vertical:true)
                            }
                        }
                        if i == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }.textSelection(.enabled).font(.system(size:12)).padding(10)
            }.background(Color.wash,in:RoundedRectangle(cornerRadius:10))
        case .code(let language,let code):
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text(language.isEmpty ? "代码" : language).font(.system(size:11,weight:.medium,design:.monospaced))
                    Spacer()
                    Button { copyMessage(code) } label: { Label("复制",systemImage:"doc.on.doc") }
                        .buttonStyle(.plain).font(.system(size:11))
                }.foregroundStyle(Color.muted)
                Divider().overlay(Color.line)
                ScrollView(.horizontal,showsIndicators:false) {
                    Text(verbatim:code).font(.system(size:12,design:.monospaced))
                        .textSelection(.enabled).fixedSize()
                }
            }.padding(11).background(Color.wash,in:RoundedRectangle(cornerRadius:10))
        case let .resource(label,url,image):
            ReferenceCard(model:model,label:label,url:url,image:image)
        case let .image(label,data):
            InlinePicture(source:.bytes(data),label:label.isEmpty ? "图片" : label)
        }
    }

    private func copyMessage(_ source: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source,forType:.string)
    }
}

struct InlinePicture: View {
    enum Source: Equatable {
        case file(URL)
        case bytes(Data)

        // Local image uploads are stored under these otherwise hidden directories.
        static func mayPreview(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
            guard url.isFileURL, (url.host ?? "").isEmpty, !url.path.hasPrefix("/Volumes/"),
                  !url.path.hasPrefix("/net/"), !url.path.hasPrefix("/Network/"),
                  MessageDocument.imageExtensions.contains(url.pathExtension.lowercased()) else { return false }
            let path = url.standardizedFileURL.path
            if !url.pathComponents.contains(where:{ $0.hasPrefix(".") }) { return true }
            for folder in [".codex/attachments",".codex/generated_images",".workbuddy/clipboard-images",".workbuddy/blobs"] {
                let root = home.appendingPathComponent(folder).path + "/"
                guard path.hasPrefix(root) else { continue }
                return !path.dropFirst(root.count).split(separator:"/").contains(where:{ $0.hasPrefix(".") })
            }
            return false
        }

        func load() -> CGImage? {
            let source: CGImageSource?
            switch self {
            case .file(let url):
                // Do not hydrate cloud placeholders, follow symlinks, read
                // hidden paths or hit a mounted share during a scroll.
                guard Self.mayPreview(url),
                      let props = try? url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey,
                          .volumeIsLocalKey,.ubiquitousItemDownloadingStatusKey]),
                      props.volumeIsLocal == true, props.isRegularFile == true, props.isSymbolicLink != true,
                      props.ubiquitousItemDownloadingStatus != .notDownloaded,
                      Self.mayPreview(url.resolvingSymlinksInPath()),
                      (props.fileSize ?? .max) <= 24*1024*1024 else { return nil }
                source = CGImageSourceCreateWithURL(url as CFURL,nil)
            case .bytes(let data):
                guard data.count <= 3*1024*1024 else { return nil }
                source = CGImageSourceCreateWithData(data as CFData,nil)
            }
            guard let source, CGImageSourceGetCount(source) > 0,
                  let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [String:Any],
                  let w = props[kCGImagePropertyPixelWidth as String] as? Int,
                  let h = props[kCGImagePropertyPixelHeight as String] as? Int,
                  w > 0, h > 0, w <= 64_000_000 / h else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceShouldCacheImmediately:true,
                kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:820
            ] as CFDictionary)
        }
    }

    let source: Source
    let label: String
    @State private var thumbnail: CGImage?
    @State private var done = false

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative:thumbnail,scale:2).resizable().interpolation(.high).scaledToFit()
                    .frame(maxWidth:415,maxHeight:198,alignment:.leading)
                    .clipShape(RoundedRectangle(cornerRadius:10))
                    .accessibilityLabel(label)
            } else {
                Label(done ? "图片暂不可预览" : "正在载入图片",systemImage:"photo")
                    .font(.caption).foregroundStyle(Color.muted).padding(.vertical,8)
            }
        }.task(id:source) {
            thumbnail = nil
            done = false
            let value = await Task.detached(priority:.utility) { [source] in source.load() }.value
            guard !Task.isCancelled else { return }
            thumbnail = value
            done = true
        }
    }
}

private struct ReferenceCard: View {
    let model: IslandModel
    let label: String
    let url: URL
    let image: Bool

    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            if image && url.isFileURL {
                Button { show() } label: { InlinePicture(source:.file(url),label:label) }
                    .buttonStyle(.plain).help("快速查看")
            }
            HStack(spacing:8) {
                Button { show() } label: {
                    HStack(spacing:10) {
                        Image(systemName:icon).font(.system(size:17)).foregroundStyle(Color.ocean).frame(width:24)
                        VStack(alignment:.leading,spacing:3) {
                            Text(verbatim:label.isEmpty ? url.lastPathComponent : label)
                                .font(.system(size:13,weight:.semibold))
                            Text(verbatim:subtitle).foregroundStyle(Color.muted).font(.system(size:11))
                        }.lineLimit(1).truncationMode(.middle)
                        Spacer(minLength:1)
                        Image(systemName:url.isFileURL ? "eye" : "arrow.up.right")
                            .font(.system(size:12)).foregroundStyle(Color.muted)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(url.isFileURL ? url.path : url.absoluteString)
                if url.isFileURL {
                    IconButton("folder","在访达中显示",size:24) { reveal() }
                }
            }.padding(9).background(Color.wash,in:RoundedRectangle(cornerRadius:11))
                .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(Color.line))
                .contextMenu {
                    Button(url.isFileURL ? "快速查看" : "在浏览器中打开",action:show)
                    if url.isFileURL {
                        Button("在访达中显示",action:reveal)
                        Button("添加到暂存区") {
                            do { model.add(try LinkTarget(file:url)) }
                            catch { model.report("找不到此文件") }
                        }
                    }
                    Button("复制地址") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.isFileURL ? url.path : url.absoluteString,forType:.string)
                    }
                }
        }
    }

    private var subtitle: String {
        if !url.isFileURL { return url.host ?? "外部链接" }
        return label == url.lastPathComponent ? (url.path as NSString).abbreviatingWithTildeInPath : url.lastPathComponent
    }

    private var icon: String {
        if !url.isFileURL { return "globe" }
        if image { return "photo" }
        switch url.pathExtension.lowercased() {
        case "html","htm": return "safari"
        case "app": return "app.dashed"
        case "pdf","md","txt": return "doc.text"
        case "": return "folder"
        default: return "doc"
        }
    }

    private func reveal() {
        guard FileManager.default.fileExists(atPath:url.path) else { model.report("找不到此文件"); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func show() {
        guard url.isFileURL else { NSWorkspace.shared.open(url); return }
        guard FileManager.default.fileExists(atPath:url.path) else { model.report("找不到此文件"); return }
        model.preview.show(url)
    }
}
