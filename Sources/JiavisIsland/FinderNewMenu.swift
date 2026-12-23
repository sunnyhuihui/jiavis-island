#if DEBUG || FINDER_EXTENSION
import AppKit
import FinderSync
#if FINDER_EXTENSION
import OSLog
#endif
#if !FINDER_EXTENSION
import IslandCore
#endif

@objc protocol FinderMenuAction: AnyObject {
    func jarvisCreateFile(_ item: NSMenuItem)
}

final class FileCreationMenu: NSObject, FinderMenuAction {
    private let snapshot: () -> FinderMenu?
    private let target: () -> URL?
    private let create: (FinderMenu, URL, String) -> Void
    private var claim: ((FinderMenu, URL) -> Bool)?
    weak var receiver: FinderMenuAction?
    private var choices = [Int:Choice]()
    private var nextTag = Int.random(in:1...1_000_000)

    init(snapshot: @escaping () -> FinderMenu?, target: @escaping () -> URL?,
         create: @escaping (FinderMenu, URL, String) -> Void) {
        self.snapshot = snapshot
        self.target = target
        self.create = create
        super.init()
    }

    convenience init(channel: FinderChannel, target: @escaping () -> URL?, register: @escaping (Set<URL>) -> Void) {
        self.init(snapshot:channel.read,target:target) { menu,folder,id in
            channel.send(menu:menu,folder:folder,id:id)
        }
        claim = channel.claim
        let refresh: () -> Void = { [weak channel] in register(Set(channel?.read()?.roots ?? [])) }
        channel.observe(refresh)
        refresh()
    }

    func make(_ menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForContainer, let snapshot = snapshot(),
              !snapshot.entries.isEmpty, let url = target(), FinderCreate.allows(url,under:snapshot.roots),
              claim?(snapshot,url) != false else { return nil }
        let menu = NSMenu()
        let root = NSMenuItem(title:"新建文件",action:nil,keyEquivalent:"")
        root.image = NSImage(systemSymbolName:"doc.badge.plus",accessibilityDescription:nil)
        let children = NSMenu(title:root.title)
        // Finder proxies actions to the principal FIFinderSync object. Keep
        // Swift values here instead of expecting representedObject to cross XPC.
        choices.removeAll(keepingCapacity:true)
        for option in snapshot.entries {
            let item = NSMenuItem(title:option.title + "  ·  ." + option.suffix,action:#selector(FinderMenuAction.jarvisCreateFile(_:)),keyEquivalent:"")
            item.target = receiver ?? self
            item.tag = nextTag
            choices[nextTag] = Choice(menu:snapshot,url:url,id:option.id)
            nextTag += 1
            children.addItem(item)
        }
        root.submenu = children
        menu.addItem(root)
        return menu
    }

    private struct Choice {
        let menu: FinderMenu
        let url: URL
        let id: String
    }

    func jarvisCreateFile(_ item: NSMenuItem) {
        let current = target()
        #if FINDER_EXTENSION
        Logger(subsystem:"app.jiavis.island.finderlab",category:"menu").debug("Finder action. Known item: \(self.choices[item.tag] != nil), has container: \(current != nil)")
        #endif
        guard let choice = choices[item.tag], let current,
              current.standardizedFileURL.path == choice.url.standardizedFileURL.path else { return }
        create(choice.menu,current,choice.id)
    }
}
#endif
