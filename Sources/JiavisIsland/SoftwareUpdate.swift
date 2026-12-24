import AppKit
import SwiftUI
import IslandCore

@MainActor
final class SoftwareUpdate: ObservableObject {
    enum Phase: Equatable {
        case idle, checking, current, sameSignatureRequired, downloading, ready(URL), opening, failed(String)
    }

    let version: String
    private let defaults: UserDefaults
    let keepsFinderSignature: Bool
    private let latest: (String) async throws -> IslandRelease?
    private let download: (IslandRelease) async throws -> URL
    private var task: Task<Void, Never>?
    private var checkedAtLaunch = false
    private var manual = false
    var show: (_ manual: Bool) -> Void = { _ in }
    var close: () -> Void = {}

    @Published private(set) var phase = Phase.idle
    @Published private(set) var release: IslandRelease?
    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: "automaticUpdateChecks")
            if !automatic && !manual { cancel(); close() }
        }
    }

    init(version: String, defaults: UserDefaults = .standard,
         keepsFinderSignature: Bool = FinderFeature.hasExtension,
         latest: @escaping (String) async throws -> IslandRelease? = GitHubUpdates.latest,
         download: @escaping (IslandRelease) async throws -> URL = GitHubUpdates.download) {
        self.version = version
        self.keepsFinderSignature = keepsFinderSignature
        self.defaults = defaults
        self.latest = latest
        self.download = download
        automatic = defaults.object(forKey: "automaticUpdateChecks") as? Bool ?? true
    }

    func checkAtLaunch() {
        guard !checkedAtLaunch else { return }
        checkedAtLaunch = true
        if automatic && version != "开发版" { check(manually: false) }
    }

    func check(manually requested: Bool = true) {
        if task != nil {
            if requested { manual = true; show(true) }
            return
        }
        manual = requested
        release = nil
        phase = .checking
        if manual { show(true) }
        task = Task {
            do {
                try Task.checkCancellation()
                let newer = try await latest(version)
                try Task.checkCancellation()
                guard let newer else { finish(.current); return }
                release = newer
                // An ad-hoc preview lacks the signed Finder App Group.
                if keepsFinderSignature {
                    finish(.sameSignatureRequired)
                    if !manual { show(false) }
                    return
                }
                phase = .downloading
                if !manual { show(false) }
                let file = try await download(newer)
                try Task.checkCancellation()
                finish(.ready(file))
            } catch {
                if !Task.isCancelled { finish(.failed(error.localizedDescription)) }
            }
        }
    }

    func openPackage() {
        guard case .ready(let file) = phase, let release else { return }
        phase = .opening
        task = Task {
            do {
                try await GitHubUpdates.verifyBeforeOpening(file, release: release)
                try Task.checkCancellation()
                guard NSWorkspace.shared.open(file) else { throw UpdateError.openFailed }
                finish(.ready(file))
                close()
            } catch {
                if !Task.isCancelled { finish(.failed(error.localizedDescription)) }
            }
        }
    }

    func cancel() {
        task?.cancel()
        if task != nil { finish(.idle) }
    }

    private func finish(_ result: Phase) {
        phase = result
        task = nil
    }

    var status: String {
        switch phase {
        case .idle: return "当前版本 " + version
        case .checking: return "正在检查 GitHub Releases…"
        case .current: return "GitHub 暂无更高版本 · 当前 " + version
        case .sameSignatureRequired: return "当前应用带访达扩展。请从发布页下载源码，用原团队签名更新，以保留右键菜单和授权。"
        case .downloading: return "正在下载安装包并校验…"
        case .ready: return "安装包已就绪 · SHA-256 校验通过"
        case .opening: return "正在重新校验安装包…"
        case .failed(let reason): return reason
        }
    }
}

struct UpdateSettings: View {
    @ObservedObject var updates: SoftwareUpdate
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("启动时自动检查更新")
                Spacer()
                Toggle("启动时自动检查更新", isOn: $updates.automatic).labelsHidden()
            }
            Text(updates.keepsFinderSignature
                 ? "与 GitHub 使用相同版本号。发现新版会显示说明，请用原签名更新以保留访达扩展。"
                 : "只检查 GitHub Releases 中已发布的版本。发现新版会显示说明并下载 Mac 安装包，由你决定何时安装。")
                .font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("检查更新…") { updates.check() }
                Text(updates.status).font(.system(size: 12)).foregroundStyle(Color.muted).lineLimit(2)
            }
        }
    }
}

struct UpdatePanel: View {
    @ObservedObject var updates: SoftwareUpdate
    let book: Artwork

    private var versionLine: String {
        var parts = ["当前版本 " + updates.version]
        if let release = updates.release {
            parts.append(release.preview ? "预览版" : "正式版")
            if let size = release.size {
                parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
            }
        }
        return parts.joined(separator: " · ")
    }

    private var header: some View {
        HStack(spacing: 14) {
            JarvisLogo(book: book, size: 50, active: false)
            VStack(alignment: .leading, spacing: 4) {
                Text(updates.release.map { "发现新版本 " + $0.version } ?? "jiavis-island").font(.title2.bold())
                Text(versionLine).foregroundStyle(Color.muted)
            }
            Spacer()
            Link("发布页 ↗", destination: updates.release?.page ?? IslandRelease.releases)
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            switch updates.phase {
            case .checking, .downloading, .opening:
                ProgressView().controlSize(.small)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            default:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.jade)
            }
            Text(updates.status).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if let release = updates.release {
                ScrollView {
                    Text(verbatim: release.notes.isEmpty ? "此版本未提供更新说明。" : release.notes)
                        .textSelection(.enabled).lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }.frame(height: 180)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.line))
                Text(updates.keepsFinderSignature ? "在新版源码根目录执行 SIGNING_IDENTITY=\"Apple Development\" make install。"
                     : "打开镜像后，请先从菜单栏退出旧版，再将应用拖回原安装位置替换。")
                    .font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
            status
            HStack {
                Spacer()
                Button("隐私与安全性") { FinderFeature.privacy() }
                    .help("如系统拦截已核验的安装包，可在此查看详情")
                Button(updates.release == nil ? "关闭" : "稍后") { updates.close() }
                    .keyboardShortcut(.cancelAction)
                switch updates.phase {
                case .ready:
                    Button("打开安装包") { updates.openPackage() }.buttonStyle(.borderedProminent)
                case .failed:
                    Button("重试") { updates.check() }.buttonStyle(.borderedProminent)
                default: EmptyView()
                }
            }
        }.padding(22).frame(width: 466).background(Color.ink)
            .foregroundStyle(Color.letters).tint(.jade).font(.system(size: 13))
    }
}
