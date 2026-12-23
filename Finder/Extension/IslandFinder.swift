import AppKit
import FinderSync

/// Do not consult the Finder selection or a front window. Only a background
/// menu provides a container URL representing the user's actual click.
@objc(IslandFinder)
final class IslandFinder: FIFinderSync, FinderMenuAction {
    private let menus: FileCreationMenu?

    override init() {
        let controller = FIFinderSyncController.default()
        menus = FinderChannel.shared().map { channel in
            FileCreationMenu(channel:channel,target:{ controller.targetedURL() }) { controller.directoryURLs = $0 }
        }
        super.init()
        menus?.receiver = self
        if menus == nil { controller.directoryURLs = [] }
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? { menus?.make(menuKind) }

    func jarvisCreateFile(_ item: NSMenuItem) { menus?.jarvisCreateFile(item) }
}
