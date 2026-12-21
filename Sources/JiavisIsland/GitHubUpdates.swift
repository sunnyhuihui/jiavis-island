import Foundation
import CoreServices
import IslandCore

enum UpdateError: LocalizedError {
    case busy, invalid, missingPackage, verification, openFailed
    var errorDescription: String? {
        switch self {
        case .busy: return "GitHub 暂时限制了请求，请稍后再试。"
        case .invalid: return "未能读取 GitHub 发布信息，请稍后重试。"
        case .missingPackage: return "此版本缺少可校验的 Mac 安装包，请查看发布页。"
        case .verification: return "安装包校验失败，已停止打开。请重试或查看发布页。"
        case .openFailed: return "未能打开磁盘镜像，请从发布页安装。"
        }
    }
}

/// No account, shared cookies, agent or device data.
enum GitHubUpdates {
    static let feed = URL(string: "https://api.github.com/repos/sunnyhuihui/jiavis-island/releases?per_page=30")!
    private static let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("app.jiavis.island/Updates/jiavis-island-update.dmg")

    static func latest(_ version: String) async throws -> IslandRelease? {
        let data: Data
        do { data = try await read(feed) }
        catch UpdateError.busy where version.hasPrefix("0.") {
            let atom = try await read(IslandRelease.releases.appendingPathExtension("atom"))
            guard let item = try IslandRelease.latestPreview(atom: atom, after: version) else { return nil }
            let sums = item.dmg.deletingLastPathComponent().appendingPathComponent("SHA256SUMS")
            // A missing manifest must not hide the release notes or permit an unchecked download.
            guard let data = try? await read(sums) else { return item }
            return item.withChecksums(data)
        }
        do { return try IslandRelease.latest(in: data, after: version) }
        catch { throw UpdateError.invalid }
    }

    private static func read(_ url: URL) async throws -> Data {
        let file = try await fetch(url, limit: 4 * 1024 * 1024)
        defer { try? FileManager.default.removeItem(at: file) }
        return try Data(contentsOf: file)
    }

    static func download(_ release: IslandRelease) async throws -> URL {
        try await download(release, to: cache)
    }

    static func download(_ release: IslandRelease, to target: URL) async throws -> URL {
        guard release.canDownload else { throw UpdateError.missingPackage }
        if release.verifies(target) { return target }
        let files = FileManager.default
        var staged = try await fetch(release.dmg, limit: release.size ?? IslandRelease.maxSize)
        defer { try? files.removeItem(at: staged) }
        guard release.verifies(staged) else { throw UpdateError.verification }
        try Task.checkCancellation()
        try LocalData.ensure(target.deletingLastPathComponent())
        // Keep macOS download provenance and Gatekeeper checks intact.
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
            kLSQuarantineDataURLKey as String: release.dmg,
            kLSQuarantineOriginURLKey as String: release.page
        ]
        try staged.setResourceValues(values)
        if files.fileExists(atPath: target.path) {
            _ = try files.replaceItemAt(target, withItemAt: staged, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: staged, to: target)
        }
        return target
    }

    static func verifyBeforeOpening(_ url: URL, release: IslandRelease) async throws {
        guard release.verifies(url) else { throw UpdateError.verification }
    }

    private static func fetch(_ url: URL, limit: Int) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = url.pathExtension == "dmg" ? 120 : 20
        let session = URLSession(configuration: config, delegate: Redirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("jiavis-island-update", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await session.download(for: request)
        do {
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw UpdateError.invalid }
            if [403, 429].contains(http.statusCode) { throw UpdateError.busy }
            guard http.statusCode == 200, let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= limit else { throw UpdateError.invalid }
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    final class Redirects: NSObject, URLSessionTaskDelegate {
        static func allowed(_ url: URL) -> Bool {
            url.scheme == "https" && url.port == nil && url.user == nil && url.password == nil &&
                ["release-assets.githubusercontent.com", "objects.githubusercontent.com",
                 "github-releases.githubusercontent.com"].contains(url.host)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            let allowed = task.originalRequest?.url != GitHubUpdates.feed && request.url.map(Self.allowed) == true
            completionHandler(allowed ? request : nil)
        }
    }
}
