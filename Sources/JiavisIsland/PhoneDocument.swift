import Foundation
import IslandCore
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// File URLs and bytes remain on this Mac. The pairing can redeem a reference
/// only while the corresponding conversation is being viewed.
struct PhoneDocument {
    enum Source: Equatable {
        case file(URL,URL)
        case image(Data)
        case text(String)
    }
    var detail: MobileDetail
    var references = [UUID:Source]()

    init(conversation: UUID, rows: [SessionStep], cwd: String?, files: Bool, live: Bool,
         page: Int, prior: [UUID:Source], home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let eligible = rows.filter { $0.kind == .assistant || $0.kind == .user }
        detail = MobileDetail(conversation,lines:[],hasEarlier:false,live:live,files:files)
        detail.page = page
        let encoder = JSONEncoder()
        var bytes = 0
        var index = 0
        var previous = prior
        for row in eligible.reversed() {
            var parts = [String]()
            var assets = [MobileAsset]()
            var resources = [UUID:Source]()
            func add(_ title: String, _ kind: MobileAsset.Kind, _ source: Source? = nil, web: URL? = nil) {
                guard assets.count < 12 else { return }
                let label = String(title.prefix(96))
                if let source {
                    let id = previous.first(where:{ $0.value == source })?.key ?? UUID()
                    resources[id] = source
                    previous[id] = nil
                    assets.append(MobileAsset(id,label,kind))
                } else {
                    // Placeholders are not redeemable on the Mac.
                    assets.append(MobileAsset(UUID(),label,kind,web:web))
                }
            }
            for block in MessageDocument(row,cwd:cwd).blocks {
                switch block {
                case .paragraph(let text): parts.append(text)
                case .heading(let level,let text): parts.append(String(repeating:"#",count:level) + " " + text)
                case .quote(let text): parts.append("> " + text)
                case .separator: parts.append("---")
                case .table(let table): parts.append("~~~表格\n" + table.map { $0.joined(separator:"  |  ") }.joined(separator:"\n") + "\n~~~")
                case .code(let language,let text): parts.append("~~~" + language + "\n" + text + "\n~~~")
                case .image(let name,let data):
                    if files { add(name.isEmpty ? "图片" : name,.image,.image(data)) }
                    else { add("图片",.unavailable) }
                case .resource(let label,let url,_):
                    if !url.isFileURL {
                        if ["https","http"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil,
                           url.absoluteString.utf8.count < 2048 {
                            add(label.isEmpty ? url.host ?? "网页" : label,.web,web:url)
                        }
                    } else if files, let (source,kind) = Self.local(url,cwd:cwd,home:home) {
                        let display = url.path.contains("/.workbuddy/blobs/") && !label.isEmpty ? label : url.lastPathComponent
                        add(display,kind,source)
                    } else {
                        add(files ? url.lastPathComponent : "本地附件",.unavailable)
                    }
                }
            }
            let full = parts.joined(separator:"\n\n")
            var text = full
            if text.utf8.count > 11500 {
                // Keep the changing end visible, with an explicit way to read the full answer.
                let suffix = full.utf8.suffix(9800).drop(while:{ $0 & 0xc0 == 0x80 })
                text = "…\n" + String(decoding:suffix,as:UTF8.self)
                if assets.count >= 12 { assets.removeLast() }
                add("查看完整消息",.text,.text(full))
            }
            var line = MobileLine(text,fromUser:row.kind == .user)
            line.date = row.date
            if !assets.isEmpty { line.assets = assets }
            var size = (try? encoder.encode(line).count) ?? 30000
            if size > 22000 {
                line = MobileLine("…\n" + String(full.suffix(1000)),fromUser:row.kind == .user)
                let id = UUID()
                line.assets = [MobileAsset(id,"查看完整消息",.text)]
                resources = [id:.text(full)]
                size = (try? encoder.encode(line).count) ?? 8000
            }
            if bytes > 0 && (bytes + size > 25300 || detail.lines.count == 24) {
                if index == page { detail.hasEarlier = true; break }
                index += 1
                bytes = 0
                detail.lines = []
                references = [:]
            }
            bytes += size
            detail.lines.append(line)
            for asset in line.assets ?? [] { references[asset.id] = resources[asset.id] }
        }
        detail.lines.reverse()
    }

    private static let textExtensions: Set<String> = [
        "md","mdx","txt","log","csv","tsv","json","html","htm","xml","css","js","ts","tsx","jsx","py","go","java","swift","rs","c","cpp","h","sql","yaml","yml","toml","diff","patch"
    ]
    static func local(_ url: URL, cwd: String?, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> (Source,MobileAsset.Kind)? {
        guard url.isFileURL, (url.host ?? "").isEmpty else { return nil }
        let path = url.standardizedFileURL
        let ext = path.pathExtension.lowercased()
        let image = MessageDocument.imageExtensions.contains(ext)
        guard image || ext == "pdf" || textExtensions.contains(ext) else { return nil }
        var roots = [URL]()
        if let cwd, cwd.hasPrefix("/") {
            let project = URL(fileURLWithPath:cwd,isDirectory:true).standardizedFileURL
            if workspace(project,home:home) { roots.append(project) }
        }
        if image {
            roots += [".codex/attachments",".codex/generated_images",".workbuddy/clipboard-images"].map { home.appendingPathComponent($0) }
            if path.lastPathComponent.range(of:#"^codex-clipboard-[a-fA-F0-9-]{36}\.(png|jpg|jpeg|heic)$"#,options:.regularExpression) != nil {
                roots.append(FileManager.default.temporaryDirectory.standardizedFileURL)
            }
        }
        let blobs = home.appendingPathComponent(".workbuddy/blobs").standardizedFileURL
        if path.path.hasPrefix(blobs.path + "/"),
           path.path.dropFirst(blobs.path.count+1).range(of:#"^[0-9a-f]{2}/[0-9a-f]{64}\.[a-zA-Z0-9]+$"#,options:.regularExpression) != nil {
            roots.append(blobs)
        }
        for root in roots where path.path.hasPrefix(root.path + "/") {
            let relative = path.path.dropFirst(root.path.count + 1).lowercased().split(separator:"/")
            guard !relative.contains(where:{ $0.hasPrefix(".") || ["node_modules","secrets","credentials","private"].contains($0) }),
                  let file = relative.last, !["secret","credential","password","access_token","id_rsa","private_key","service-account","auth.json"].contains(where:{ file.contains($0) })
            else { continue }
            return (.file(path,root),image ? .image : ext == "pdf" ? .document : .text)
        }
        return nil
    }

    static func workspace(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let path = url.standardizedFileURL.path
        let root = home.standardizedFileURL.path
        guard path.hasPrefix(root + "/"), path != root + "/Documents", path != root + "/Desktop", path != root + "/Downloads",
              !path.hasPrefix(root + "/Library/"), path != root + "/Library" else { return false }
        return !path.dropFirst(root.count+1).split(separator:"/").contains(where:{ $0.hasPrefix(".") })
    }

    private static func read(_ url: URL, root: URL) -> Data? {
        guard url.path.hasPrefix(root.path + "/"),
              url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
              let props = try? url.resourceValues(forKeys:[.volumeIsLocalKey,.isRegularFileKey,.ubiquitousItemDownloadingStatusKey]),
              props.isRegularFile == true, props.volumeIsLocal == true, props.ubiquitousItemDownloadingStatus != .notDownloaded
        else { return nil }
        let fd = open(url.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var info = stat()
        var path = [CChar](repeating:0,count:Int(MAXPATHLEN))
        let maxSize = textExtensions.contains(url.pathExtension.lowercased()) ? 512*1024 : 16*1024*1024
        guard fstat(fd,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1, info.st_size <= maxSize,
              fcntl(fd,F_GETPATH,&path) != -1,
              URL(fileURLWithPath:String(cString:path)).standardizedFileURL.path == url.path,
              let data = try? handle.read(upToCount:maxSize+1), data.count <= maxSize else { return nil }
        return data
    }

    static func preview(_ id: UUID, source: Source, page: Int) -> MobilePreview? {
        guard (0..<1000).contains(page) else { return nil }
        let bytes: Data
        switch source {
        case .file(let url,let root):
            guard let data = read(url,root:root) else { return nil }
            let ext = url.pathExtension.lowercased()
            if textExtensions.contains(ext) {
                guard let raw = String(data:data,encoding:.utf8), !raw.contains("\0") else { return nil }
                return textPreview(id,text:raw,page:page,redact:true)
            }
            if ext == "pdf" {
                guard let provider = CGDataProvider(data:data as CFData), let pdf = CGPDFDocument(provider),
                      !pdf.isEncrypted, let target = pdf.page(at:page+1) else { return nil }
                let rect = target.getBoxRect(.cropBox)
                guard rect.width > 0, rect.height > 0, max(rect.width,rect.height) < 50000 else { return nil }
                let scale = 1350 / max(rect.width,rect.height)
                let rotated = target.rotationAngle % 180 != 0
                let w = max(1,Int((rotated ? rect.height : rect.width)*scale))
                let h = max(1,Int((rotated ? rect.width : rect.height)*scale))
                let area = CGRect(x:0,y:0,width:w,height:h)
                guard let ctx = context(w,h) else { return nil }
                ctx.setFillColor(gray:1,alpha:1)
                ctx.fill(area)
                ctx.concatenate(target.getDrawingTransform(.cropBox,rect:area,rotate:0,preserveAspectRatio:true))
                ctx.drawPDFPage(target)
                guard let raster = ctx.makeImage(), let output = jpeg(raster) else { return nil }
                return MobilePreview(id,page:page,count:min(pdf.numberOfPages,1000),image:output)
            }
            bytes = data
        case .image(let data): bytes = data
        case .text(let text): return textPreview(id,text:text,page:page,redact:false)
        }
        guard page == 0, bytes.count <= 16*1024*1024, let src = CGImageSourceCreateWithData(bytes as CFData,nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any],
              let w = props[kCGImagePropertyPixelWidth as String] as? Int,
              let h = props[kCGImagePropertyPixelHeight as String] as? Int, w > 0, h > 0, w <= 64000000/h,
              let raster = CGImageSourceCreateThumbnailAtIndex(src,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:1360
              ] as CFDictionary), let output = jpeg(raster) else { return nil }
        return MobilePreview(id,page:0,count:1,image:output)
    }

    private static func textPreview(_ id: UUID, text: String, page: Int, redact: Bool) -> MobilePreview? {
        // Work in scalar boundaries. Control characters may expand sixfold in JSON.
        let data = (redact ? SessionStep.redacted(text) : text).unicodeScalars
        var pages = [String]()
        var value = ""
        var cost = 0
        for scalar in data {
            cost += scalar.value < 32 ? 6 : 4
            if cost > 18500 { pages.append(value); value = ""; cost = 4 }
            value.unicodeScalars.append(scalar)
        }
        pages.append(value)
        guard pages.indices.contains(page) else { return nil }
        return MobilePreview(id,page:page,count:pages.count,text:pages[page])
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    // Never send EXIF, the original file or a PDF with embedded actions.
    private static func jpeg(_ source: CGImage) -> Data? {
        for scale in [1.0,0.8,0.6,0.44,0.32,0.22,0.16] {
            let w = max(1,Int(Double(source.width)*scale)), h = max(1,Int(Double(source.height)*scale))
            guard let ctx = context(w,h) else { return nil }
            ctx.setFillColor(gray:1,alpha:1)
            ctx.fill(CGRect(x:0,y:0,width:w,height:h))
            ctx.interpolationQuality = .high
            ctx.draw(source,in:CGRect(x:0,y:0,width:w,height:h))
            let result = NSMutableData()
            guard let thumb = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithData(result,UTType.jpeg.identifier as CFString,1,nil) else { return nil }
            CGImageDestinationAddImage(dest,thumb,[kCGImageDestinationLossyCompressionQuality:0.78] as CFDictionary)
            if CGImageDestinationFinalize(dest), result.length <= 28500 { return result as Data }
        }
        return nil
    }
}
