import XCTest
import AppKit
@testable import PasteCore

final class PasteCoreTests: XCTestCase {
    private var tempDir: URL!
    private var paths: StoragePaths!
    private var store: SQLiteStore!
    private var configStore: ConfigStore!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PluckTests-\(UUID().uuidString)", isDirectory: true)
        paths = StoragePaths(baseDirectory: tempDir)
        store = try SQLiteStore(paths: paths)
        configStore = ConfigStore(paths: paths)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testClassification() {
        let link = ClipboardClassifier.classifyText("https://developer.apple.com/swiftui", sourceBundleID: "com.apple.Safari")
        XCTAssertEqual(link.type, .link)
        XCTAssertEqual(link.urlString, "https://developer.apple.com/swiftui")

        let color = ClipboardClassifier.classifyText("#38bdf8", sourceBundleID: "com.figma.Desktop")
        XCTAssertEqual(color.type, .color)
        XCTAssertEqual(color.hexColor, "#38BDF8")

        let code = ClipboardClassifier.classifyText("func hello() {\n  return 42\n}", sourceBundleID: "com.apple.dt.Xcode")
        XCTAssertEqual(code.type, .code)

        let text = ClipboardClassifier.classifyText("买菜清单：牛奶、鸡蛋", sourceBundleID: "com.apple.Notes")
        XCTAssertEqual(text.type, .text)

        let now = Date()
        let exactToday = RelativeTimeFormatter.exactTimeString(for: now, now: now)
        XCTAssertEqual(exactToday.count, 5) // HH:mm
        XCTAssertTrue(exactToday.contains(":"))
    }

    func testDeduplicationAndFTSSearch() throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_060)

        let id1 = try store.recordTextItem(
            text: "Hello SwiftUI Liquid Glass",
            type: .text,
            title: "Hello SwiftUI Liquid Glass",
            previewText: "Hello SwiftUI Liquid Glass",
            sourceAppName: "Notes",
            sourceAppBundleID: "com.apple.Notes",
            now: t1
        )
        let id2 = try store.recordTextItem(
            text: "Hello SwiftUI Liquid Glass",
            type: .text,
            title: "Hello SwiftUI Liquid Glass",
            previewText: "Hello SwiftUI Liquid Glass",
            sourceAppName: "Safari",
            sourceAppBundleID: "com.apple.Safari",
            now: t2
        )

        XCTAssertEqual(id1, id2)

        let items = try store.fetchSummaries(filter: .all, query: "Liquid")
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.copyCount, 2)
        XCTAssertEqual(items.first?.sourceAppName, "Safari")
    }

    func testPinProtectionDuringPruning() throws {
        let oldDate = Date(timeIntervalSinceNow: -40 * 86400)
        let pinnedID = try store.recordTextItem(
            text: "Important API Token Note",
            type: .text,
            title: "Important",
            previewText: "Important API Token Note",
            sourceAppName: "Notes",
            sourceAppBundleID: "com.apple.Notes",
            now: oldDate
        )
        try store.togglePin(id: pinnedID)

        _ = try store.recordTextItem(
            text: "Expired disposable text",
            type: .text,
            title: "Expired",
            previewText: "Expired disposable text",
            sourceAppName: "Notes",
            sourceAppBundleID: "com.apple.Notes",
            now: oldDate
        )

        try store.pruneExpired(retentionDays: .thirtyDays, maxCount: .count1000)

        let remaining = try store.fetchSummaries()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.id, pinnedID)
        XCTAssertTrue(remaining.first?.isPinned ?? false)
    }

    func testAnalyticsDailyAndHourly() throws {
        let cal = Calendar.current
        let now = Date()
        let todayHour14 = cal.date(bySettingHour: 14, minute: 15, second: 0, of: now)!
        let yesterdayHour10 = cal.date(byAdding: .day, value: -1, to: cal.date(bySettingHour: 10, minute: 0, second: 0, of: now)!)!

        _ = try store.recordTextItem(
            text: "Today item 1",
            type: .text,
            title: "Today item 1",
            previewText: "Today item 1",
            sourceAppName: "Xcode",
            sourceAppBundleID: "com.apple.dt.Xcode",
            now: todayHour14
        )
        _ = try store.recordTextItem(
            text: "Today item 2",
            type: .code,
            title: "Today item 2",
            previewText: "Today item 2",
            sourceAppName: "Xcode",
            sourceAppBundleID: "com.apple.dt.Xcode",
            now: todayHour14
        )
        _ = try store.recordTextItem(
            text: "Yesterday item",
            type: .link,
            title: "example.com",
            previewText: "https://example.com",
            sourceAppName: "Safari",
            sourceAppBundleID: "com.apple.Safari",
            urlString: "https://example.com",
            now: yesterdayHour10
        )

        let analytics = try store.fetchAnalytics(days: 7, now: now)
        XCTAssertEqual(analytics.todayCount, 2)
        XCTAssertEqual(analytics.totalInRange, 3)
        XCTAssertEqual(analytics.peakHour, 14)
        XCTAssertEqual(analytics.peakHourCount, 2)
        XCTAssertEqual(analytics.dailyStats.count, 7)
        XCTAssertEqual(analytics.hourlyStats.count, 24)
        XCTAssertEqual(analytics.topApps.first?.appName, "Xcode")
    }

    func testImageStorageGeneratesThumbnail() throws {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 600,
            pixelsHigh: 400,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 600, height: 400).fill()
        NSGraphicsContext.restoreGraphicsState()

        let pngData = rep.representation(using: .png, properties: [:])!
        let saved = try ImageStorage.persistImageData(pngData, paths: paths, maxThumbnailPixel: 240)

        XCTAssertEqual(saved.width, 600)
        XCTAssertEqual(saved.height, 400)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.originalPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.thumbnailPath))
    }

    func testMCPServerHandlerTools() throws {
        _ = try store.recordTextItem(
            text: "MCP searchable snippet",
            type: .text,
            title: "MCP snippet",
            previewText: "MCP searchable snippet",
            sourceAppName: "Terminal",
            sourceAppBundleID: "com.apple.Terminal"
        )

        // MCP must be disabled by default until user enables it manually
        XCTAssertFalse(AppConfig.default.mcpEnabled)
        XCTAssertEqual(AppConfig.default.mcpReadScope, .recent10)
        XCTAssertTrue(AppConfig.default.mcpRedactSensitive)
        XCTAssertFalse(AppConfig.default.mcpAllowWrite)

        var writtenText: String?
        let handler = MCPServerHandler(store: store, configStore: configStore) { txt in
            writtenText = txt
        }

        // Verify disabled by default
        let defaultBlockedResp = handler.handleLine(#"{"jsonrpc":"2.0","id":0,"method":"tools/call","params":{"name":"get_recent_clipboard","arguments":{}}}"#)
        XCTAssertTrue(defaultBlockedResp!.contains("disabled"))

        // Enable MCP and allow write for tool testing
        var enabled = AppConfig.default
        enabled.mcpEnabled = true
        enabled.mcpAllowWrite = true
        configStore.save(enabled)

        let initResp = handler.handleLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        XCTAssertNotNil(initResp)
        XCTAssertTrue(initResp!.contains("pluck"))

        let listResp = handler.handleLine(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#)
        XCTAssertTrue(listResp!.contains("get_recent_clipboard"))
        XCTAssertTrue(listResp!.contains("get_clipboard_stats"))

        let searchResp = handler.handleLine(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"search_clipboard","arguments":{"query":"MCP"}}}"#)
        XCTAssertTrue(searchResp!.contains("MCP searchable snippet"))

        let copyResp = handler.handleLine(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"copy_to_clipboard","arguments":{"text":"from AI"}}}"#)
        XCTAssertEqual(writtenText, "from AI")
        XCTAssertTrue(copyResp!.contains("Copied 7 characters"))

        // Verify disabling MCP blocks tool calls
        var disabled = AppConfig.default
        disabled.mcpEnabled = false
        configStore.save(disabled)
        let blockedResp = handler.handleLine(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"get_recent_clipboard","arguments":{}}}"#)
        XCTAssertTrue(blockedResp!.contains("disabled"))
    }

    func testMCPSensitiveContentFilterAndReadScopes() throws {
        XCTAssertTrue(SensitiveContentFilter.containsSensitiveData("OPENAI_KEY sk-abcdefghijklmnopqrstuvwxyz123456"))
        XCTAssertTrue(SensitiveContentFilter.containsSensitiveData("token: ghp_1234567890abcdefghij1234567890"))
        XCTAssertTrue(SensitiveContentFilter.containsSensitiveData("password=mySuperSecret99"))
        XCTAssertTrue(SensitiveContentFilter.containsSensitiveData("card 4532 0151 1283 0366"))
        XCTAssertFalse(SensitiveContentFilter.containsSensitiveData("Order ID 12345678901234567 note"))

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for i in 1...12 {
            try store.recordTextItem(
                text: "Normal note \(i)",
                type: .text,
                title: "Normal note \(i)",
                previewText: "Normal note \(i)",
                sourceAppName: "Notes",
                sourceAppBundleID: "com.apple.Notes",
                now: base.addingTimeInterval(Double(i * 10))
            )
        }
        try store.recordTextItem(
            text: "secret=topSecretPassword123",
            type: .text,
            title: "secret=topSecretPassword123",
            previewText: "secret=topSecretPassword123",
            sourceAppName: "Notes",
            sourceAppBundleID: "com.apple.Notes",
            now: base.addingTimeInterval(200)
        )

        var cfg = AppConfig.default
        cfg.mcpEnabled = true
        cfg.mcpReadScope = .recent10
        cfg.mcpRedactSensitive = true
        configStore.save(cfg)

        let handler = MCPServerHandler(store: store, configStore: configStore)
        let recentResp = handler.handleLine(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"get_recent_clipboard","arguments":{"limit":50}}}"#) ?? ""
        XCTAssertFalse(recentResp.contains("topSecretPassword123"))
        XCTAssertTrue(recentResp.contains("Normal note 12"))
        // Item #1 and #2 fall outside recent10 window
        XCTAssertFalse(recentResp.contains("\"Normal note 1\""))
        XCTAssertFalse(recentResp.contains("\"Normal note 2\""))

        // searchOnly blocks direct recent listing while allowing search
        cfg.mcpReadScope = .searchOnly
        configStore.save(cfg)
        let recentBlocked = handler.handleLine(#"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"get_recent_clipboard","arguments":{}}}"#) ?? ""
        XCTAssertTrue(recentBlocked.contains("searchOnly"))
        let searchResp = handler.handleLine(#"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"search_clipboard","arguments":{"query":"Normal note 1"}}}"#) ?? ""
        XCTAssertTrue(searchResp.contains("Normal note 1"))
        XCTAssertFalse(searchResp.contains("topSecretPassword123"))
    }

    func testConfigDecodingDefaultsNewFields() throws {
        let legacyJSON = #"{"autoCloseAfterCopy":false}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AppConfig.self, from: legacyJSON)
        XCTAssertFalse(decoded.autoCloseAfterCopy)
        XCTAssertEqual(decoded.shortcutDisplayString, "⌘2")
        XCTAssertEqual(decoded.screenshotShortcutDisplayString, "⌘1")
    }

    func testPaginationOffsetAndLimit() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for i in 1...5 {
            _ = try store.recordTextItem(
                text: "Paginated item \(i)",
                type: .text,
                title: "Item \(i)",
                previewText: "Paginated item \(i)",
                sourceAppName: "Notes",
                sourceAppBundleID: "com.apple.Notes",
                now: base.addingTimeInterval(Double(i * 10))
            )
        }
        let page1 = try store.fetchSummaries(filter: .all, query: "", limit: 3, offset: 0)
        let page2 = try store.fetchSummaries(filter: .all, query: "", limit: 3, offset: 3)
        XCTAssertEqual(page1.map(\.title), ["Item 5", "Item 4", "Item 3"])
        XCTAssertEqual(page2.map(\.title), ["Item 2", "Item 1"])
    }

    func testOCRServiceAndLanguageSuggestion() async throws {
        XCTAssertEqual(OCRService.suggestedTargetLanguage(for: "Hello Swift"), .zhHans)
        XCTAssertEqual(OCRService.suggestedTargetLanguage(for: "你好世界"), .en)

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 480,
            pixelsHigh: 120,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 480, height: 120).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 36, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        NSAttributedString(string: "Hello Pluck", attributes: attrs).draw(at: NSPoint(x: 24, y: 38))
        NSGraphicsContext.restoreGraphicsState()

        let cgImage = try XCTUnwrap(rep.cgImage)
        let recognized = try await OCRService.recognizeText(from: cgImage)
        XCTAssertTrue(recognized.localizedCaseInsensitiveContains("Hello"))
    }

    func testLegacyDirectoryAndSQLitePathMigration() throws {
        let fm = FileManager.default
        let legacyRoot = tempDir.appendingPathComponent("ZijianPaste", isDirectory: true)
        let targetRoot = tempDir.appendingPathComponent("Pluck", isDirectory: true)
        let legacyPaths = StoragePaths(baseDirectory: legacyRoot)
        let legacyStore = try SQLiteStore(paths: legacyPaths)
        let thumbPath = legacyPaths.thumbnailsDirectory.appendingPathComponent("sample.jpg").path
        let origPath = legacyPaths.blobsDirectory.appendingPathComponent("sample.png").path
        fm.createFile(atPath: thumbPath, contents: Data([1, 2, 3]))
        fm.createFile(atPath: origPath, contents: Data([4, 5, 6]))
        let saved = SavedImageResult(
            originalPath: origPath,
            thumbnailPath: thumbPath,
            width: 100,
            height: 80,
            byteSize: 3,
            contentHash: "legacy-img-hash"
        )
        try legacyStore.recordImageItem(
            saved: saved,
            sourceAppName: "Preview",
            sourceAppBundleID: "com.apple.Preview"
        )

        StoragePaths.migrateLegacyDirectoryIfNeeded(from: legacyRoot, to: targetRoot)
        XCTAssertFalse(fm.fileExists(atPath: legacyRoot.path))
        XCTAssertTrue(fm.fileExists(atPath: targetRoot.path))

        let migratedStore = try SQLiteStore(paths: StoragePaths(baseDirectory: targetRoot))
        let items = try migratedStore.fetchSummaries(filter: .all, query: "", limit: 10, offset: 0)
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertTrue(item.thumbnailPath?.contains("/Pluck/thumbnails/sample.jpg") == true)
        XCTAssertTrue(item.originalPath?.contains("/Pluck/blobs/sample.png") == true)
        XCTAssertTrue(fm.fileExists(atPath: item.thumbnailPath ?? ""))
        XCTAssertTrue(fm.fileExists(atPath: item.originalPath ?? ""))
    }

    func testUpdateCheckerVersionComparisonAndParsing() throws {
        XCTAssertTrue(UpdateChecker.isVersionNewer("v1.0.1", than: "1.0.0"))
        XCTAssertTrue(UpdateChecker.isVersionNewer("1.2.0", than: "1.1.9"))
        XCTAssertFalse(UpdateChecker.isVersionNewer("v1.0.0", than: "1.0.0"))
        XCTAssertFalse(UpdateChecker.isVersionNewer("0.9.5", than: "1.0.0"))

        let jsonNewer = #"{"tag_name":"v1.1.0","html_url":"https://github.com/manzijian/Pluck/releases/tag/v1.1.0","body":"Bug fixes"}"#.data(using: .utf8)!
        let statusNewer = UpdateChecker.parseLatestRelease(data: jsonNewer, currentVersion: "1.0.0")
        guard case .updateAvailable(let cur, let release) = statusNewer else {
            return XCTFail("Expected updateAvailable")
        }
        XCTAssertEqual(cur, "1.0.0")
        XCTAssertEqual(release.version, "1.1.0")
        XCTAssertEqual(release.notes, "Bug fixes")

        let jsonSame = #"{"tag_name":"v1.0.0","html_url":"https://github.com/manzijian/Pluck/releases/tag/v1.0.0","body":""}"#.data(using: .utf8)!
        XCTAssertEqual(
            UpdateChecker.parseLatestRelease(data: jsonSame, currentVersion: "1.0.0"),
            .upToDate(currentVersion: "1.0.0")
        )
    }

    func testAutoPasteAfterSelectLegacyDecodingDefaultsFalse() throws {
        XCTAssertFalse(AppConfig.default.autoPasteAfterSelect)

        let legacyJSON = #"{"autoCloseAfterCopy":true,"launchAtLogin":false}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AppConfig.self, from: legacyJSON)
        XCTAssertFalse(decoded.autoPasteAfterSelect)
        XCTAssertTrue(decoded.autoCloseAfterCopy)

        var updated = decoded
        updated.autoPasteAfterSelect = true
        let reencoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(AppConfig.self, from: reencoded)
        XCTAssertTrue(roundTripped.autoPasteAfterSelect)
    }

    func testBumpDuplicateImageIfPresent() throws {
        let missing = try store.bumpDuplicateImageIfPresent(
            contentHash: "unknown-image-hash",
            sourceAppName: "Preview",
            sourceAppBundleID: "com.apple.Preview"
        )
        XCTAssertNil(missing)

        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_120)
        let saved = SavedImageResult(
            originalPath: paths.blobsDirectory.appendingPathComponent("img.png").path,
            thumbnailPath: paths.thumbnailsDirectory.appendingPathComponent("img.jpg").path,
            width: 320,
            height: 240,
            byteSize: 1024,
            contentHash: "known-image-hash"
        )
        let insertedID = try store.recordImageItem(
            saved: saved,
            sourceAppName: "Preview",
            sourceAppBundleID: "com.apple.Preview",
            now: t1
        )

        let bumpedID = try store.bumpDuplicateImageIfPresent(
            contentHash: "known-image-hash",
            sourceAppName: "Safari",
            sourceAppBundleID: "com.apple.Safari",
            now: t2
        )
        XCTAssertEqual(bumpedID, insertedID)

        let items = try store.fetchSummaries(filter: .image, query: "", limit: 10, offset: 0)
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.id, insertedID)
        XCTAssertEqual(item.copyCount, 2)
        XCTAssertEqual(item.sourceAppName, "Safari")
        XCTAssertEqual(item.sourceAppBundleID, "com.apple.Safari")
    }
}
