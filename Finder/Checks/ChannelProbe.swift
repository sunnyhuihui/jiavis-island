import AppKit
import FinderSync

/// Run as separate host and reader processes. The second is signed with the
/// same App Group and sandbox entitlements as the extension in the lab build.
@main
enum ChannelProbe {
    static func wait(_ condition: () -> Bool, _ label: String) {
        let end = Date()+8
        while !condition() {
            guard Date() < end else { print("Timeout: " + label); exit(1) }
            RunLoop.main.run(until:Date()+0.025)
        }
    }
    static func main() throws {
        let args = CommandLine.arguments
        let group = args[2]
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:group)
        else { print("Group container unavailable"); exit(1) }
        let folder = URL(fileURLWithPath:args[3],isDirectory:true)
        let sequence = [0,7,5,4,2,3,6,1,7,6,5,0,3,2,1,4,7]
        let step = root.appendingPathComponent("matrix.step")
        let ack = root.appendingPathComponent("matrix.ack")
        func write(_ file: URL, _ number: Int) throws { try Data([UInt8(number)]).write(to:file,options:.atomic) }
        func at(_ file: URL, _ number: Int) -> Bool { (try? Data(contentsOf:file).first) == UInt8(number) }
        let channel = FinderChannel(root:root,prefix:group)
        let off = root.appendingPathComponent("disabled.flag")
        let ready = root.appendingPathComponent("ready.flag")
        let done = root.appendingPathComponent("done.flag")
        let clean = [off,ready,done,step,ack]
        func signal(_ file: URL) throws { try Data([1]).write(to:file,options:.atomic) }
        func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath:file.path) }
        if args[1] == "host" {
            let fm = FileManager.default
            for file in clean { try? fm.removeItem(at:file) }
            defer { for file in clean { try? fm.removeItem(at:file) } }
            var prefs = FinderOptions()
            var received = [FinderRequest]()
            var output = [URL]()
            defer { for file in output { try? fm.removeItem(at:file) } }
            func push() throws {
                try channel.publish(FinderMenu(prefs,roots:[folder])) { request in
                    received.append(request)
                    if let file = try? FinderCreate.create(request.id,in:request.folder,roots:[folder],
                                                         options:prefs,resources:root) { output.append(file) }
                }
            }
            try push()
            try signal(ready)
            wait({ received.count == 1 },"first click")
            prefs.enabled = false
            try push()
            wait({ exists(off) },"extension observed disable")
            prefs.enabled = true
            try push()
            wait({ received.count == 2 && exists(done) },"second click after enabling")
            guard received.map(\.id) == ["jarvis.md","jarvis.json"],
                  received.allSatisfy({ $0.folder.path == folder.path }) else { exit(1) }
            prefs.newFile = false
            try push()
            guard output.count == 2, output[0].deletingLastPathComponent().path == folder.path,
                  try Data(contentsOf:output[0]) == Data(), try Data(contentsOf:output[1]) == Data("{}\n".utf8)
            else { print("Output check failed"); exit(1) }
            wait({ at(ack,0) },"matrix ready")
            for (index,bits) in sequence.enumerated() {
                prefs.enabled = bits & 4 != 0
                prefs.address = bits & 2 != 0
                prefs.newFile = bits & 1 != 0
                try push()
                try write(step,index+1)
                wait({ at(ack,index+1) },"matrix acknowledgement")
            }
            channel.invalidate()
            wait({ at(ack,sequence.count+1) },"host stopped")
            guard received.count == 2, try fm.contentsOfDirectory(atPath:folder.path).count == 2 else { exit(1) }
            print("PASS host · exactly two files outside App Group, both in the clicked directory")
        } else {
            wait({ exists(ready) },"host")
            let probe = folder.appendingPathComponent("sandbox-" + UUID().uuidString)
            do {
                try Data().write(to:probe,options:.withoutOverwriting)
                try FileManager.default.removeItem(at:probe)
                print("Sandbox unexpectedly allowed direct writes"); exit(1)
            } catch {
                guard (error as NSError).code == NSFileWriteNoPermissionError else { throw error }
            }
            print("PASS sandbox · no direct write access to destination")
            _ = NSApplication.shared
            var updates = 0, registered = Set<URL>()
            var clicked: URL? = folder
            let provider = FileCreationMenu(channel:channel,target:{ clicked }) { dirs in
                registered = dirs
                updates += 1
            }
            guard let first = channel.read(), registered == [folder],
                  provider.make(.contextualMenuForItems) == nil,
                  provider.make(.contextualMenuForSidebar) == nil,
                  provider.make(.toolbarItemMenu) == nil,
                  let menu = provider.make(.contextualMenuForContainer), menu.items.first?.title == "新建文件",
                  let submenu = menu.items.first?.submenu, submenu.items.count == 9 else {
                print("Menu unavailable"); exit(1)
            }
            let other = FinderChannel(root:root,prefix:group)
            guard channel.claim(first,folder:folder), !other.claim(first,folder:folder),
                  other.claim(first,folder:root), channel.claim(first,folder:folder) else { exit(1) }
            print("PASS menu · concurrent provider suppressed for one directory only")
            clicked = nil
            guard provider.make(.contextualMenuForContainer) == nil else { exit(1) }
            submenu.performActionForItem(at:2)
            clicked = folder
            // Finder returns an action with a proxied menu item. It carries
            // a tag, with no Swift object identity or representedObject.
            let forwarded = NSMenuItem()
            forwarded.tag = submenu.items[1].tag
            guard forwarded.tag != 0 else { exit(1) }
            provider.jarvisCreateFile(forwarded)
            wait({ updates >= 2 && registered.isEmpty && channel.read() == nil },"disabled notification")
            guard provider.make(.contextualMenuForContainer) == nil else { exit(1) }
            submenu.performActionForItem(at:3)
            guard !channel.send(menu:first,folder:folder,id:"jarvis.py") else { exit(1) }
            try signal(off)
            wait({ updates >= 3 && !registered.isEmpty && channel.read() != nil },"enabled notification")
            submenu.performActionForItem(at:4)
            guard let next = channel.read(), next.epoch != first.epoch,
                  !channel.send(menu:first,folder:folder,id:"jarvis.sh"),
                  !channel.send(menu:next,folder:root,id:"jarvis.txt"),
                  let fresh = provider.make(.contextualMenuForContainer)?.items.first?.submenu else { exit(1) }
            guard fresh.items[1].tag != forwarded.tag else { exit(1) }
            provider.jarvisCreateFile(forwarded)
            fresh.performActionForItem(at:5)
            try signal(done)
            wait({ updates >= 4 && registered.isEmpty && channel.read() == nil },"new file switch")
            print("PASS extension peer · invalidation, stale menu, wrong target, individual disable")
            var prior = updates
            try write(ack,0)
            for (index,bits) in sequence.enumerated() {
                let enabled = bits & 5 == 5
                wait({ at(step,index+1) && updates > prior },"registration notification")
                guard (registered == [folder]) == enabled, registered.isEmpty != enabled,
                      (provider.make(.contextualMenuForContainer) != nil) == enabled else { exit(1) }
                submenu.performActionForItem(at:1)
                prior = updates
                try write(ack,index+1)
            }
            wait({ updates > prior && registered.isEmpty && channel.read() == nil },"shutdown")
            try write(ack,sequence.count+1)
            print("PASS extension peer · 17 transitions, all 8 switch states, host shutdown")
        }
    }
}
