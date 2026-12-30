import Foundation

public struct GitHubReleaseInfo: Sendable, Equatable {
    public let tagName: String
    public let version: String
    public let htmlURL: URL
    public let notes: String

    public init(tagName: String, version: String, htmlURL: URL, notes: String) {
        self.tagName = tagName
        self.version = version
        self.htmlURL = htmlURL
        self.notes = notes
    }
}

public enum UpdateCheckStatus: Sendable, Equatable {
    case upToDate(currentVersion: String)
    case updateAvailable(currentVersion: String, release: GitHubReleaseInfo)
    case unavailable(message: String)
}

public enum UpdateChecker {
    public static let defaultRepo = "manzijian/Pluck"

    private struct GitHubLatestReleasePayload: Decodable {
        let tag_name: String
        let html_url: String
        let body: String?
    }

    public static func currentAppVersion(bundle: Bundle = .main) -> String {
        if let ver = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
           !ver.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return normalizeVersion(ver)
        }
        return "1.0.0"
    }

    public static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    public static func isVersionNewer(_ remote: String, than current: String) -> Bool {
        let rParts = parseVersionComponents(remote)
        let cParts = parseVersionComponents(current)
        let count = max(rParts.count, cParts.count)
        for idx in 0..<count {
            let rVal = idx < rParts.count ? rParts[idx] : 0
            let cVal = idx < cParts.count ? cParts[idx] : 0
            if rVal != cVal {
                return rVal > cVal
            }
        }
        return false
    }

    private static func parseVersionComponents(_ version: String) -> [Int] {
        let normalized = normalizeVersion(version)
        let core = normalized.split(separator: "-", maxSplits: 1).first.map(String.init) ?? normalized
        return core.split(separator: ".").map { part in
            let digits = part.prefix { $0.isNumber }
            return Int(digits) ?? 0
        }
    }

    public static func parseLatestRelease(data: Data, currentVersion: String) -> UpdateCheckStatus {
        let decoder = JSONDecoder()
        guard let payload = try? decoder.decode(GitHubLatestReleasePayload.self, from: data),
              let url = URL(string: payload.html_url) else {
            return .unavailable(message: "版本信息解析失败")
        }

        let remoteVersion = normalizeVersion(payload.tag_name)
        let current = normalizeVersion(currentVersion)
        let release = GitHubReleaseInfo(
            tagName: payload.tag_name,
            version: remoteVersion,
            htmlURL: url,
            notes: payload.body ?? ""
        )

        if isVersionNewer(remoteVersion, than: current) {
            return .updateAvailable(currentVersion: current, release: release)
        }
        return .upToDate(currentVersion: current)
    }

    public static func checkForUpdates(
        repo: String = defaultRepo,
        currentVersion: String = currentAppVersion()
    ) async -> UpdateCheckStatus {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            return .unavailable(message: "无效的仓库地址")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Pluck/\(normalizeVersion(currentVersion))", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 404 {
                    return .unavailable(message: "暂无公开版本")
                }
                guard (200...299).contains(http.statusCode) else {
                    return .unavailable(message: "请求失败 (\(http.statusCode))")
                }
            }
            return parseLatestRelease(data: data, currentVersion: currentVersion)
        } catch {
            return .unavailable(message: "网络不可用")
        }
    }
}
