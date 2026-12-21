import AppKit
import IslandCore

/// A running app can be hidden without closing a document. Ask Launch Services
/// to reopen inactive apps so an app with no open windows gets a new one.
final class ApplicationSwitch {
    private var generation = 0

    func toggle(_ target: LinkTarget, failed: @escaping () -> Void) {
        generation &+= 1
        let request = generation
        let url = target.location
        guard url.isFileURL, target.kind == .application else { failed(); return }
        let workspace = NSWorkspace.shared
        if let app = workspace.frontmostApplication, app.bundleURL?.path == url.path, !app.isHidden {
            // On macOS 26 hide() may return false before the successful hide
            // notification. Only diagnose a refusal after the transition settles.
            if !app.hide() {
                DispatchQueue.main.asyncAfter(deadline:.now() + 0.35) { [weak self] in
                    guard self?.generation == request, app.isActive, !app.isHidden, !app.isTerminated else { return }
                    failed()
                }
            }
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.promptsUserIfNeeded = false
        workspace.openApplication(at:url, configuration:configuration) { [weak self] app, error in
            guard app == nil || error != nil else { return }
            DispatchQueue.main.async { [weak self] in
                if self?.generation == request { failed() }
            }
        }
    }
}

enum AppWindows {
    /// The same application-only overview as Control-Down, supplied by macOS.
    /// Let Launch Services start the system bundle without taking focus.
    /// The system helper accepts "2" for App Exposé, not the desktop-wide view.
    static func show(failed: @escaping () -> Void) {
        let url = URL(fileURLWithPath:"/System/Applications/Mission Control.app", isDirectory:true)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["2"]
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.openApplication(at:url, configuration:configuration) { _, error in
            if error != nil { DispatchQueue.main.async { failed() } }
        }
    }

    /// The count is limited to ordinary windows on the current desktop.
    /// Minimized windows and other Spaces are managed by App Exposé itself.
    static func count(for pid: pid_t) -> Int? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String:Any]] else { return nil }
        return count(info, pid:pid)
    }

    static func count(_ info: [[String:Any]], pid: pid_t) -> Int {
        info.reduce(into:0) { count, row in
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  row[kCGWindowLayer as String] as? Int == 0,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = row[kCGWindowBounds as String] as? [String:Any],
                  let rect = CGRect(dictionaryRepresentation:bounds as CFDictionary),
                  rect.width >= 40, rect.height >= 40 else { return }
            count += 1
        }
    }
}
