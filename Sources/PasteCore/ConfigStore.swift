import Foundation

public final class ConfigStore: @unchecked Sendable {
    private let configURL: URL
    private let lock = NSLock()

    public init(paths: StoragePaths = StoragePaths()) {
        self.configURL = paths.configURL
    }

    public func load() -> AppConfig {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: configURL) else {
            return .default
        }
        return (try? JSONDecoder().decode(AppConfig.self, from: data)) ?? .default
    }

    public func save(_ config: AppConfig) {
        lock.lock()
        defer { lock.unlock() }
        let dir = configURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: configURL, options: .atomic)
        }
    }
}
