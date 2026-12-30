import Foundation

public struct StoragePaths: Sendable {
    public let baseDirectory: URL
    public let databaseURL: URL
    public let blobsDirectory: URL
    public let thumbnailsDirectory: URL
    public let configURL: URL

    public init(baseDirectory: URL? = nil) {
        let root: URL
        if let baseDirectory {
            root = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            let target = appSupport.appendingPathComponent("Pluck", isDirectory: true)
            let legacy = appSupport.appendingPathComponent("ZijianPaste", isDirectory: true)
            Self.migrateLegacyDirectoryIfNeeded(from: legacy, to: target)
            root = target
        }
        self.baseDirectory = root
        self.databaseURL = root.appendingPathComponent("clipboard.sqlite")
        self.blobsDirectory = root.appendingPathComponent("blobs", isDirectory: true)
        self.thumbnailsDirectory = root.appendingPathComponent("thumbnails", isDirectory: true)
        self.configURL = root.appendingPathComponent("config.json")
    }

    public static func migrateLegacyDirectoryIfNeeded(from legacyRoot: URL, to targetRoot: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyRoot.path), !fm.fileExists(atPath: targetRoot.path) else {
            return
        }
        let parent = targetRoot.deletingLastPathComponent()
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try? fm.moveItem(at: legacyRoot, to: targetRoot)
    }

    public func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: thumbnailsDirectory, withIntermediateDirectories: true)
    }

    public func totalStorageBytes() -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        let urls = [databaseURL, blobsDirectory, thumbnailsDirectory]
        for url in urls {
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let fileSize = attrs[.size] as? NSNumber,
               (attrs[.type] as? FileAttributeType) == .typeRegular {
                total += fileSize.int64Value
                continue
            }
            if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let fileURL as URL in enumerator {
                    if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
                       let size = values.fileSize {
                        total += Int64(size)
                    }
                }
            }
        }
        // Include WAL/SHM sidecars if present
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: databaseURL.path + suffix)
            if let attrs = try? fm.attributesOfItem(atPath: sidecar.path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }
}
