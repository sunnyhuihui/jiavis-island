import Foundation
import IslandCore

func finderChecks() throws {
    try fixture("Finder preferences, upgrade and disabled states") { root in
        let url = root.appendingPathComponent("Finder.json")
        let defaults = try FinderOptions.load(url)
        check(defaults.enabled && defaults.showsAddress && defaults.offersFiles,"all three enabled on first use")
        try Data(#"{"enabled":false,"newFile":false}"#.utf8).write(to:url)
        let legacy = try FinderOptions.load(url)
        check(!legacy.enabled && legacy.address && !legacy.newFile,"missing preference is independent")
        for n in 0..<8 {
            var prefs = FinderOptions()
            prefs.enabled = n & 1 != 0
            prefs.address = n & 2 != 0
            prefs.newFile = n & 4 != 0
            let before = prefs
            for _ in 0..<10 {
                prefs.enabled.toggle()
                try LocalData.save(prefs,at:url)
                prefs = try FinderOptions.load(url)
                check(prefs.showsAddress == (prefs.enabled && before.address),"path setting survived reload")
                check(prefs.offersFiles == (prefs.enabled && before.newFile),"menu setting survived reload")
            }
            check(prefs == before,"round trip restores both independent choices")
        }
        try Data("{".utf8).write(to:url)
        rejects("corrupt preferences do not silently re-enable") { _ = try FinderOptions.load(url) }
    }
    try fixture("Finder+ adopts preview choices only on first launch") { root in
        let preview = root.appendingPathComponent("Preview.json")
        let file = root.appendingPathComponent("Finder.json")
        var previous = FinderOptions()
        previous.enabled = false
        previous.newFile = false
        previous.templates.insert(FinderTemplate("项目计划","md",content:"# 计划"),at:0)
        try LocalData.save(previous,at:preview)
        let original = try Data(contentsOf:preview)
        let initial = try FinderOptions.load(file,preview:preview)
        check(initial == previous,"preserve preview switch states, order and custom templates")
        try LocalData.save(FinderOptions(),at:file)
        try check(FinderOptions.load(file,preview:preview) == FinderOptions(),"never replace main app settings")
        try Data("{".utf8).write(to:file)
        rejects("do not overwrite damaged main settings") { _ = try FinderOptions.load(file,preview:preview) }
        try check(Data(contentsOf:preview) == original,"preview retained")
        try FileManager.default.removeItem(at:file)
        try Data("{".utf8).write(to:preview)
        rejects("corrupt preview cannot re-enable Finder") { _ = try FinderOptions.load(file,preview:preview) }
        try FileManager.default.removeItem(at:preview)
        try check(FinderOptions.load(file,preview:preview) == FinderOptions(),"no previous preview")
    }
    try fixture("Finder window coordinates, tiling and available toolbar space") { _ in
        let left = CGRect(x:-1920,y:-180,width:1920,height:1080)
        let top = CGRect(x:0,y:900,width:1800,height:1200)
        let a = FinderGeometry.cocoa(CGRect(x:-1650,y:120,width:900,height:680),primaryTop:900)
        check(a == CGRect(x:-1650,y:100,width:900,height:680),"negative horizontal origin")
        let b = FinderGeometry.cocoa(CGRect(x:60,y:-900,width:440,height:310),primaryTop:900)
        check(b.minY == 1490,"secondary display above primary")
        for (win,screen) in [(a,left),(b,top)] {
            let frame = FinderGeometry.frame(window:win,visible:screen,toolbar:nil,controls:[])
            check(frame != nil && screen.contains(frame!) && frame!.minY == win.maxY,"attached without a gap or overlap")
            check(frame!.minX == win.minX + 20 && frame!.maxX == win.maxX - 20,"inset from Finder corners")
        }
        let full = CGRect(x:0,y:0,width:1440,height:900)
        let tight = CGRect(x:20,y:368,width:244,height:500)
        let exact = FinderGeometry.frame(window:tight,visible:full,toolbar:nil,controls:[])
        check(exact?.minY == tight.maxY && exact?.maxY == full.maxY && exact?.width == 244,"exact fit above a narrow window")
        check(FinderGeometry.frame(window:tight.offsetBy(dx:0,dy:1),visible:full,toolbar:nil,controls:[]) == nil,"no clipping on a one-point deficit")
        let tiled = CGRect(x:0,y:0,width:720,height:900)
        let bar = CGRect(x:0,y:854,width:720,height:46)
        let near = CGRect(x:0,y:860,width:125,height:32)
        let far = CGRect(x:480,y:860,width:230,height:32)
        let gap = FinderGeometry.frame(window:tiled,visible:full,toolbar:bar,controls:[far,near])
        check(gap != nil && bar.contains(gap!) && !gap!.intersects(near) && !gap!.intersects(far),"safe toolbar gap")
        check(FinderGeometry.frame(window:tiled,visible:full,toolbar:bar,controls:[bar]) == nil,"crowded toolbar")
        check(FinderGeometry.frame(window:full,visible:full,toolbar:nil,controls:[]) == nil,"do not cover unknown controls")
        check(FinderGeometry.frame(window:tiled,visible:full,toolbar:bar,controls:[.zero]) == nil,"ignore unrelated controls")
        check(FinderGeometry.frame(window:a,visible:top,toolbar:nil,controls:[]) == nil,"off-space")
        check(FinderGeometry.frame(window:CGRect(x:120,y:40,width:138,height:210),visible:full,toolbar:nil,controls:[]) == nil,"tiny window")
    }
    try fixture("Finder title drag, file drag, stale frames and resize") { _ in
        let win = CGRect(x:-1420,y:310,width:872,height:406)
        let down = CGPoint(x:win.midX,y:win.maxY-24)
        let moved = CGPoint(x:down.x+67,y:down.y-42)
        check(FinderDrag(window:win,pointer:CGPoint(x:win.midX,y:win.midY)) == nil,"file drag is not window motion")
        check(FinderDrag(window:win,pointer:CGPoint(x:win.minX+1,y:down.y)) == nil,"resize border")
        guard var drag = FinderDrag(window:win,pointer:down) else { preconditionFailure("title area") }
        check(drag.position(at:moved) == nil,"toolbar item press cannot move a stationary strip")
        drag.observe(win)
        check(drag.position(at:moved) == nil,"unchanged WindowServer frame")
        drag.observe(win.offsetBy(dx:6,dy:-5))
        check(drag.position(at:moved) == win.offsetBy(dx:67,dy:-42),"follow the current pointer without waiting on a stale frame")
        check(drag.position(at:down) == win,"reverse direction")
        check(drag.position(at:CGPoint(x:down.x+900,y:down.y)) == nil,"large jump falls back to real frame")
        drag.observe(win.insetBy(dx:12,dy:0))
        check(drag.position(at:moved) == nil,"resize cancels prediction")
        drag.observe(win)
        check(drag.position(at:moved) == nil,"requires a fresh gesture after resize")
    }
    try fixture("Finder drag across stacked displays with a late window read") { _ in
        let lower = CGRect(x:0,y:0,width:1440,height:900)
        let upper = CGRect(x:0,y:900,width:1920,height:1080)
        let win = CGRect(x:352,y:160,width:872,height:406)
        let start = CGPoint(x:win.midX,y:win.maxY-24)
        guard var drag = FinderDrag(window:win,pointer:start) else { preconditionFailure("title area") }
        func frame(_ measured: CGRect, _ pointer: CGPoint) -> CGRect? {
            FinderGeometry.moving(window:measured,drag:drag,pointer:pointer,visible:[lower,upper])
        }
        let first = win.offsetBy(dx:110,dy:56)
        drag.observe(first)
        let jumped = CGPoint(x:start.x-64,y:start.y+980)
        check(frame(first,jumped) == nil,"never leave the strip behind on a stale screen")
        let next = win.offsetBy(dx:-64,dy:980)
        drag.observe(next)
        let target = frame(next,jumped)
        check(target?.minY == next.maxY && target?.midX == next.midX,"rejoin the same window on the upper display")
        check(frame(next,CGPoint(x:jumped.x+22,y:jumped.y-12)) == target?.offsetBy(dx:22,dy:-12),"follow between reads")
        let spanning = win.offsetBy(dx:0,dy:454)
        drag.observe(spanning)
        check(frame(spanning,CGPoint(x:start.x,y:start.y+454))?.minY == spanning.maxY,"follow the title even when most of the window is below")
        let nearTop = win.offsetBy(dx:0,dy:320)
        drag.observe(nearTop)
        check(frame(nearTop,CGPoint(x:start.x,y:start.y+320)) == nil,"no safe strip above the title")
        let resized = win.insetBy(dx:24,dy:6)
        drag.observe(resized)
        check(frame(resized,jumped)?.minY == resized.maxY,"use measured bounds for a resize")
    }
    try fixture("Finder documents and path safety") { root in
        let assets = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/FinderTemplates")
        let here = root.appendingPathComponent("示例 A",isDirectory:true)
        try LocalData.ensure(here)
        check(FinderPath.resolve(".",from:here)?.path == here.path,"current path")
        check(FinderPath.resolve("..",from:here)?.path == root.path,"parent directory")
        let fromAX = URL(fileURLWithPath:here.path,isDirectory:false)
        check(FinderPath.resolve(".",from:fromAX)?.path == here.path,"AX URL without trailing slash")
        check(FinderPath.resolve("..",from:fromAX)?.path == root.path,"AX URL moves up exactly one level")
        check(FinderPath.resolve("示例 A",from:URL(fileURLWithPath:root.path,isDirectory:false))?.path == here.path,
              "relative folder under the current AX directory")
        check(FinderPath.resolve(here.absoluteString,from:root)?.path == here.path,"escaped file URL")
        check(FinderPath.resolve("file://remote/path",from:here) == nil,"ignore remote hosts")
        check(FinderPath.visibleLevels(widths:[50,60,130,80],available:180) == [nil,2,3],"last two levels")
        check(FinderPath.levels(here).last?.path == here.path,"current directory last")
        let sentinel = here.appendingPathComponent("新建文本文档.txt")
        try Data("original".utf8).write(to:sentinel)
        var options = FinderOptions()
        options.templates.insert(FinderTemplate("笔记","md",content:"# 标题\n"),at:0)
        func create(_ id: String, _ at: URL) throws -> URL {
            try FinderCreate.create(id,in:at,roots:[root],options:options,resources:assets)
        }
        for item in options.templates {
            let saved = try create(item.id,here)
            check(saved.deletingLastPathComponent().path == here.path && saved.pathExtension == item.suffix,"correct target")
            let bytes = try Data(contentsOf:saved)
            check(item.office ? bytes.starts(with:[80,75,3,4]) : bytes == Data(item.content.utf8),"real template bytes")
            check(!FileManager.default.isExecutableFile(atPath:saved.path),"no executable bit")
            if item.suffix == "txt" { check(saved.lastPathComponent == "新建文本文档 2.txt","duplicate numbered") }
        }
        try check(Data(contentsOf:sentinel) == Data("original".utf8),"no overwrite")
        let folderLink = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at:folderLink,withDestinationURL:here)
        for bad in [folderLink,sentinel,here.appendingPathComponent("missing"),root.deletingLastPathComponent(),
                    URL(string:"x-apple.systempreferences:")!,URL(string:"file://remote/share")!] {
            rejects("invalid location") { _ = try create("jarvis.md",bad) }
        }
        let locked = root.appendingPathComponent("locked")
        try LocalData.ensure(locked)
        try FileManager.default.setAttributes([.posixPermissions:0o555],ofItemAtPath:locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:locked.path) }
        rejects("read-only target") { _ = try create("jarvis.txt",locked) }
        check(!FinderTemplate("../escape","sh").valid && !FinderTemplate("test","docx").valid,"invalid/custom Office")
        options.templates[0].visible = false
        rejects("hidden") { _ = try create(options.templates[0].id,here) }
        options.enabled = false
        rejects("disabled") { _ = try create("jarvis.json",here) }
        for invalid in [".private","Library/CloudStorage/Drive","library/Private","App.app/Contents",
                        "recent.savedSearch","Album.photoslibrary","package.bundle/Resources"] {
            check(!FinderCreate.allows(root.appendingPathComponent(invalid),under:[root]),"excluded path")
        }
        let race = root.appendingPathComponent("并发",isDirectory:true)
        try LocalData.ensure(race)
        let base = FinderOptions()
        DispatchQueue.concurrentPerform(iterations:16) { _ in
            _ = try? FinderCreate.create("jarvis.json",in:race,roots:[root],options:base,resources:assets)
        }
        let made = try FileManager.default.contentsOfDirectory(at:race,includingPropertiesForKeys:nil)
        check(made.count == 16,"concurrent drafts never replaced")
        let names = (1...16).map { "新建 JSON" + ($0 == 1 ? "" : " \($0)") + ".json" }
        check(Set(made.map(\.lastPathComponent)) == Set(names),"contiguous file numbers, no leftovers")
        try check(made.allSatisfy { try Data(contentsOf:$0) == Data("{}\n".utf8) },"all concurrent files complete")
    }
}
