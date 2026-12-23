#if DEBUG
import AppKit
import IslandCore

/// Explicit lab run on a real Finder window. Exercise our own controls, with
/// no generated keystrokes, clipboard changes, or reads of other window titles.
@MainActor
enum FinderTrial {
    static func run(_ feature: FinderFeature, folder: URL, output: URL, open: () -> Void) async {
        let parent = folder.deletingLastPathComponent()
        guard FinderFeature.isLab, feature.options.showsAddress, feature.accessibility,
              folder.resolvingSymlinksInPath().path == folder.path,
              output.resolvingSymlinksInPath().path == output.path,
              (try? LocalData.ensure(output)) != nil else { return }
        let began = ProcessInfo.processInfo.systemUptime
        var results = [String]()
        func log(_ value: String) {
            let elapsed = ProcessInfo.processInfo.systemUptime - began
            results.append(String(format:"%.3f ",elapsed) + value)
            try? results.joined(separator:"\n").write(to:output.appendingPathComponent("result.txt"),atomically:true,encoding:.utf8)
        }
        func match(_ expected: URL, id: Int32? = nil) async -> (FinderBar, Int32)? {
            let end = ProcessInfo.processInfo.systemUptime + (id == nil ? 10 : 5)
            while ProcessInfo.processInfo.systemUptime < end && feature.options.showsAddress {
                if let bar = feature.visibleBar, bar.folder?.path == expected.path {
                    guard let info = await Task.detached(operation:{ FinderNavigation.current() }).value
                    else { log("STOP Finder window unreadable"); return nil }
                    guard info.folder.path == expected.path else { log("STOP target changed"); return nil }
                    guard id == nil || id == info.id else { log("STOP window changed"); return nil }
                    guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == FinderNavigation.bundleID
                    else { log("STOP lost focus after path and window matched"); return nil }
                    guard feature.visibleBar === bar, bar.folder?.path == expected.path
                    else { log("STOP strip disappeared"); return nil }
                    return (bar,info.id)
                }
                try? await Task.sleep(nanoseconds:50_000_000)
            }
            log("STOP no matching strip; front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == FinderNavigation.bundleID) visible=\(feature.visibleBar != nil) status=\(feature.automation ?? -1)")
            return nil
        }

        log("START")
        guard await Task.detached(operation:{ FinderNavigation.permission() }).value == noErr else {
            log("STOP automation unavailable")
            return
        }
        // Allow the settings window to complete its initial activation.
        try? await Task.sleep(nanoseconds:950_000_000)
        open()
        guard let (bar,id) = await match(folder) else { return }
        log("Finder window \(id) + attached strip")
        if let rep = bar.bitmapImageRepForCachingDisplay(in:bar.bounds) {
            bar.cacheDisplay(in:bar.bounds,to:rep)
            try? rep.representation(using:.png,properties:[:])?.write(to:output.appendingPathComponent("strip.png"),options:.atomic)
        }
        guard let crumb = bar.subviews.compactMap({ $0 as? NSButton }).first(where:{ $0.title == parent.lastPathComponent }) else {
            log("STOP missing parent button")
            return
        }
        crumb.performClick(nil)
        guard let (next,_) = await match(parent,id:id) else { return }
        log("PASS parent button, unchanged Finder id")
        next.edit()
        guard let field = next.subviews.compactMap({ $0 as? NSTextField }).first,
              let editor = field.currentEditor() as? NSTextView, next.editing else { log("STOP editor not focused"); return }
        editor.string = folder.path
        guard next.control(field,textView:editor,doCommandBy:#selector(NSResponder.insertNewline(_:))),
              await match(folder,id:id) != nil else { log("STOP return"); return }
        log("PASS editor + Return, restored same Finder id")
    }
}
#endif
