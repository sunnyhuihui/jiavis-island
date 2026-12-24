import Combine
import Foundation
import WatchConnectivity

final class PhoneWatch: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = PhoneWatch()
    @MainActor @Published private(set) var summary = "正在检查已配对的手表…"
    @MainActor private var activating = false
    @MainActor private var version: String?

    @MainActor func activate() {
        guard WCSession.isSupported() else { summary = "当前设备不支持 Apple Watch"; return }
        let session = WCSession.default
        if session.activationState == .activated { updateStatus(session); return }
        guard !activating, session.activationState == .notActivated else { return }
        activating = true
        session.delegate = self
        session.activate()
        Task {
            try? await Task.sleep(nanoseconds:8_000_000_000)
            if self.activating { self.summary = "等待系统连接手表。手机功能可独立使用。" }
        }
    }

    @MainActor private func updateStatus(_ session: WCSession) {
        guard session.activationState == .activated else { summary = "等待系统连接手表"; return }
        if !session.isPaired { summary = "尚未配对 Apple Watch" }
        else if !session.isWatchAppInstalled {
            #if LOCAL_SIGN_CHECK
            summary = "尚未检测到「Jarvis 随行」。请在 Mac 上运行 Jarvis-Watch-Update.command 直装到手表。"
            #else
            summary = "尚未检测到「Jarvis 随行」。个人开发版请用 Mac 上的 Xcode 直装到手表。"
            #endif
        }
        else if session.isReachable { summary = "已连接 Jarvis 随行" + (version.map { " · " + $0 } ?? "") }
        else { summary = "已安装随行版，抬腕打开即可同步" }

        #if LOCAL_SIGN_CHECK && !targetEnvironment(simulator)
        // A locally signed build can verify installation over the phone's
        // developer connection. No device IDs, credentials, or task metadata.
        if CommandLine.arguments.contains("--check-companion") {
            struct Report: Encodable {
                var paired, installed, reachable: Bool
                var version: String?
                var timestamp = Date().timeIntervalSince1970
            }
            let result = Report(paired:session.isPaired,installed:session.isWatchAppInstalled,
                                reachable:session.isReachable,version:version)
            let path = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("companion-check.json")
            try? JSONEncoder().encode(result).write(to:path,options:[.atomic,.completeFileProtection])
        }
        #endif
    }

    @MainActor @discardableResult func publish(_ packet: WatchPacket) -> Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              let data = packet.encodedForTransfer() else { return false }
        // The fast path is only for a reachable companion. The application
        // context keeps the latest snapshot when the watch is asleep.
        if session.isReachable { session.sendMessageData(data,replyHandler:nil,errorHandler:{ _ in }) }
        do { try session.updateApplicationContext(["cards":data]); return true }
        catch { return false }
    }
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            self.activating = false
            self.updateStatus(session)
            if state == .activated { await MobileStore.shared.watchActivated() }
        }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in self.version = nil; self.summary = "正在切换手表…" }
    }
    func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in self.activating = false; self.activate() }
    }
    func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.version = nil
            self.updateStatus(session)
            await MobileStore.shared.watchActivated()
        }
    }
    func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.updateStatus(session) }
    }
    func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        receive(data,replyHandler:replyHandler)
    }
    func receive(_ data: Data,replyHandler: @escaping (Data) -> Void) {
        guard data.count < 512, let input = try? JSONDecoder().decode(WatchRequest.self,from:data) else {
            replyHandler(Data())
            return
        }
        Task { @MainActor in
            if let release = input.appVersion, let build = input.appBuild, WCSession.isSupported() {
                self.version = String(release.prefix(18)) + " (" + build.prefix(8) + ")"
                self.updateStatus(WCSession.default)
            }
            let response = await MobileStore.shared.fromWatch(input)
            replyHandler(response.encodedForTransfer() ?? Data())
        }
    }
}
