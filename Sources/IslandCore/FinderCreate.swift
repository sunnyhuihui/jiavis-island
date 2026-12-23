import Foundation
import Darwin

public enum FinderCreate {
    public enum Problem: LocalizedError {
        case unsupported, access, template, occupied, failed
        public var errorDescription: String? {
            switch self {
            case .unsupported: return "请在已登记的本地普通文件夹内新建文件。"
            case .access: return "目录无法写入，请检查文件夹权限与磁盘状态。"
            case .template: return "模板不可用或已关闭，请重新打开菜单。"
            case .occupied: return "同名文件过多，请换一个模板名称。"
            case .failed: return "未能保存文件，请检查可用空间和写入权限。"
            }
        }
    }

    public static func allows(_ url: URL, under roots: [URL]) -> Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil,
              url.path.hasPrefix("/"), !url.path.contains("\0"), url.path == url.standardizedFileURL.path,
              let base = roots.first(where: { url.path == $0.path || url.path.hasPrefix($0.path + "/") })
        else { return false }
        let pieces = url.path.dropFirst(base.path.count).split(separator:"/")
        guard pieces.first?.lowercased() != "library" else { return false }
        return !pieces.contains { part in
            part.hasPrefix(".") || ["app","bundle","pkg","savedsearch","photoslibrary","framework","appex","rtfd"]
                .contains((String(part) as NSString).pathExtension.lowercased())
        }
    }

    /// Build the complete file off to the side, then publish it atomically with
    /// RENAME_EXCL. The parent directory stays pinned to the original descriptor.
    @discardableResult
    public static func create(_ id: String, in folder: URL, roots: [URL], options: FinderOptions,
                              resources: URL) throws -> URL {
        guard options.offersFiles, let template = options.templates.first(where:{ $0.id == id && $0.visible }),
              template.valid else { throw Problem.template }
        guard allows(folder,under:roots), folder.resolvingSymlinksInPath().path == folder.path,
              let attributes = try? folder.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey,.isWritableKey,
                                                                  .volumeIsReadOnlyKey,.volumeIsLocalKey,.isUbiquitousItemKey]),
              attributes.isDirectory == true, attributes.isPackage != true, attributes.isUbiquitousItem != true,
              attributes.volumeIsLocal == true else { throw Problem.unsupported }
        guard attributes.isWritable == true, attributes.volumeIsReadOnly == false else { throw Problem.access }
        let data: Data
        if template.office {
            let url = resources.appendingPathComponent("Blank." + template.suffix)
            guard let bytes = try? Data(contentsOf:url), bytes.starts(with:[80,75,3,4]) else { throw Problem.template }
            data = bytes
        } else {
            data = Data(template.content.utf8)
        }

        let dir = open(folder.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw Problem.access }
        defer { close(dir) }
        var path = [CChar](repeating:0,count:Int(MAXPATHLEN))
        guard fcntl(dir,F_GETPATH,&path) == 0, URL(fileURLWithPath:String(cString:path)).standardizedFileURL.path == folder.path else { throw Problem.unsupported }
        let temp = ".jarvis-" + UUID().uuidString
        let fd = openat(dir,temp,O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw Problem.access }
        var published = false
        defer { if !published { unlinkat(dir,temp,0) } }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        do {
            try file.write(contentsOf:data)
            try file.close()
        } catch { throw Problem.failed }

        for i in 1...9999 {
            let name = template.filename + (i == 1 ? "" : " \(i)") + "." + template.suffix
            if renameatx_np(dir,temp,dir,name,UInt32(RENAME_EXCL)) == 0 {
                published = true
                return folder.appendingPathComponent(name)
            }
            if errno != EEXIST { throw Problem.failed }
        }
        throw Problem.occupied
    }
}
