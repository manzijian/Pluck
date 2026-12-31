import Foundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Observation
import ServiceManagement
import PasteCore

@Observable
@MainActor
final class AppState {
    let paths: StoragePaths
    let store: SQLiteStore
    let configStore: ConfigStore
    var config: AppConfig

    var items: [ClipboardItemSummary] = []
    var totalCount: Int = 0
    var hasMoreItems: Bool = false
    var activeFilter: ClipboardFilter = .all
    var searchQuery: String = ""
    var selectedItemID: Int64?
    var isPaused: Bool = false

    private let pageSize = 60
    private var isLoadingMore = false

    var toastMessage: String?
    var previewImageItem: ClipboardItemSummary?
    var previewTextItem: (summary: ClipboardItemSummary, fullText: String)?

    var analytics: ClipboardAnalytics = .empty
    var analyticsDays: Int = 7
    var memoryMB: Double = 0
    var storageBytes: Int64 = 0
    var pinnedScreenCount: Int = 0
    var arePinnedScreensHidden: Bool = false
    var availableUpdate: GitHubReleaseInfo?

    private var monitor: PasteboardMonitor?
    private var hotKeyManager: HotKeyManager?
    private var pruneTimer: Timer?
    private var updateCheckTimer: Timer?
    private var toastTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?

    var onTogglePanel: (() -> Void)?
    var onClosePanel: (() -> Void)?
    var onStartScreenshot: (() -> Void)?
    var onStartDelayedScreenshot: (() -> Void)?
    var onPinImageToScreen: ((NSImage, NSRect) -> Void)?
    var onToggleHidePinnedScreens: (() -> Void)?
    var onClearPinnedScreens: (() -> Void)?
    var onResetPinnedPassthrough: (() -> Void)?
    var onOCRImage: ((NSImage, Bool) -> Void)?
    var onTranslateText: ((String) -> Void)?
    var onOpenAnalytics: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    init() {
        let paths = StoragePaths()
        self.paths = paths
        self.configStore = ConfigStore(paths: paths)
        self.config = configStore.load()

        do {
            self.store = try SQLiteStore(paths: paths)
        } catch {
            fatalError("Failed to initialize SQLiteStore: \(error)")
        }

        setupServices()
        reloadItems()
        refreshStats()
    }

    private func setupServices() {
        let monitor = PasteboardMonitor(
            store: store,
            configProvider: { [weak self] in self?.config ?? .default },
            onNewRecord: { [weak self] in
                self?.reloadItems()
                self?.refreshStats()
            }
        )
        monitor.start()
        self.monitor = monitor

        let hk = HotKeyManager()
        hk.register(action: .togglePanel, keyCode: config.shortcutKeyCode, modifiers: config.shortcutModifiers) { [weak self] in
            self?.onTogglePanel?()
        }
        hk.register(action: .startScreenshot, keyCode: config.screenshotKeyCode, modifiers: config.screenshotModifiers) { [weak self] in
            self?.onStartScreenshot?()
        }
        self.hotKeyManager = hk

        // Periodic retention pruning every 30 minutes
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pruneExpiredNow()
            }
        }
        pruneExpiredNow()

        // Lightweight GitHub Releases update check 8s after launch and every 24h
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            await self?.checkForUpdatesInBackground()
        }
        updateCheckTimer = Timer.scheduledTimer(withTimeInterval: 86400, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.checkForUpdatesInBackground()
            }
        }
    }

    @discardableResult
    func checkForUpdatesInBackground() async -> UpdateCheckStatus {
        let status = await UpdateChecker.checkForUpdates()
        if case .updateAvailable(_, let release) = status {
            availableUpdate = release
        } else if case .upToDate = status {
            availableUpdate = nil
        }
        return status
    }

    func reloadItems() {
        searchTask?.cancel()
        do {
            let fetched = try store.fetchSummaries(filter: activeFilter, query: searchQuery, limit: pageSize, offset: 0)
            applyLoadedItems(fetched)
        } catch {
            items = []
            hasMoreItems = false
            selectedItemID = nil
        }
    }

    func scheduleSearchReload() {
        searchTask?.cancel()
        let filter = activeFilter
        let query = searchQuery
        let limit = pageSize
        let store = self.store
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let result: ([ClipboardItemSummary], Int)? = await Task.detached(priority: .userInitiated) {
                guard let fetched = try? store.fetchSummaries(filter: filter, query: query, limit: limit, offset: 0) else {
                    return nil
                }
                let total = store.totalItemCount()
                return (fetched, total)
            }.value
            guard !Task.isCancelled, let (fetched, total) = result else { return }
            self.totalCount = total
            self.applyLoadedItems(fetched)
        }
    }

    private func applyLoadedItems(_ fetched: [ClipboardItemSummary]) {
        items = fetched
        hasMoreItems = fetched.count >= pageSize
        totalCount = store.totalItemCount()
        if let current = selectedItemID, items.contains(where: { $0.id == current }) {
            return
        }
        selectedItemID = items.first?.id
    }

    func loadMoreItemsIfNeeded(currentItem: ClipboardItemSummary) {
        guard hasMoreItems, !isLoadingMore else { return }
        guard let idx = items.firstIndex(where: { $0.id == currentItem.id }),
              idx >= items.count - 9 else {
            return
        }
        isLoadingMore = true
        let filter = activeFilter
        let query = searchQuery
        let limit = pageSize
        let offset = items.count
        let store = self.store
        Task {
            let nextBatch: [ClipboardItemSummary]? = await Task.detached(priority: .userInitiated) {
                try? store.fetchSummaries(
                    filter: filter,
                    query: query,
                    limit: limit,
                    offset: offset
                )
            }.value
            self.isLoadingMore = false
            guard let nextBatch else {
                self.hasMoreItems = false
                return
            }
            guard filter == self.activeFilter, query == self.searchQuery else { return }
            self.hasMoreItems = nextBatch.count >= limit
            if !nextBatch.isEmpty {
                let existingIDs = Set(self.items.map(\.id))
                let unique = nextBatch.filter { !existingIDs.contains($0.id) }
                self.items.append(contentsOf: unique)
            }
        }
    }

    func copyItemAtIndex(_ index: Int) {
        guard index >= 0, index < items.count else { return }
        copyItem(items[index])
    }

    func pinImageToScreen(_ item: ClipboardItemSummary) {
        guard item.type == .image,
              let path = item.originalPath,
              let image = NSImage(contentsOfFile: path) else {
            return
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var targetSize = image.size
        let maxW = visible.width * 0.75
        let maxH = visible.height * 0.75
        if targetSize.width > maxW || targetSize.height > maxH {
            let ratio = min(maxW / max(1, targetSize.width), maxH / max(1, targetSize.height))
            targetSize = NSSize(width: round(targetSize.width * ratio), height: round(targetSize.height * ratio))
        }
        let origin = NSPoint(x: visible.midX - targetSize.width / 2, y: visible.midY - targetSize.height / 2)
        onPinImageToScreen?(image, NSRect(origin: origin, size: targetSize))
        onClosePanel?()
    }

    func moveSelection(delta: Int) {
        guard !items.isEmpty else { return }
        guard let currentID = selectedItemID,
              let idx = items.firstIndex(where: { $0.id == currentID }) else {
            selectedItemID = items.first?.id
            return
        }
        let nextIdx = max(0, min(items.count - 1, idx + delta))
        selectedItemID = items[nextIdx].id
    }

    func copySelectedItem() {
        guard let currentID = selectedItemID,
              let item = items.first(where: { $0.id == currentID }) else {
            return
        }
        copyItem(item)
    }

    func refreshStats() {
        let days = analyticsDays
        let store = self.store
        let paths = self.paths
        Task.detached(priority: .utility) {
            let stats = (try? store.fetchAnalytics(days: days)) ?? .empty
            let disk = paths.totalStorageBytes()
            let mem = MemoryMetrics.currentFootprintMB()
            await MainActor.run {
                self.analytics = stats
                self.storageBytes = disk
                self.memoryMB = mem
            }
        }
    }

    func copyItem(_ item: ClipboardItemSummary, plainTextOnly: Bool = false) {
        monitor?.writeItemToPasteboard(item, plainTextOnly: plainTextOnly)
        if config.autoPasteAfterSelect {
            onClosePanel?()
            if AXIsProcessTrusted() {
                showToast(item.type == .image ? "已复制图片" : "已复制")
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(75))
                    Self.postCommandVPaste()
                }
            } else {
                showToast("已复制（请在设置授权辅助功能以自动粘贴）")
            }
        } else {
            showToast(item.type == .image ? "已复制图片" : "已复制")
            if config.autoCloseAfterCopy {
                onClosePanel?()
            }
        }
    }

    private static func postCommandVPaste() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode = CGKeyCode(kVK_ANSI_V)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        keyDown?.flags = .maskCommand
        keyDown?.post(tap: .cgSessionEventTap)

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        keyUp?.flags = .maskCommand
        keyUp?.post(tap: .cgSessionEventTap)
    }

    func openLink(_ item: ClipboardItemSummary) {
        guard let urlStr = item.urlString, let url = URL(string: urlStr) else { return }
        NSWorkspace.shared.open(url)
        if config.autoCloseAfterCopy {
            onClosePanel?()
        }
    }

    func openImagePreview(_ item: ClipboardItemSummary) {
        previewImageItem = item
    }

    func openTextPreview(_ item: ClipboardItemSummary) {
        let full = (try? store.fetchFullText(id: item.id)) ?? item.previewText
        previewTextItem = (item, full)
    }

    func ocrImageItem(_ item: ClipboardItemSummary, autoTranslate: Bool) {
        guard item.type == .image,
              let path = item.originalPath,
              let image = NSImage(contentsOfFile: path) else {
            return
        }
        onClosePanel?()
        onOCRImage?(image, autoTranslate)
    }

    func translateItem(_ item: ClipboardItemSummary) {
        if item.type == .image {
            ocrImageItem(item, autoTranslate: true)
            return
        }
        let text = (try? store.fetchFullText(id: item.id)) ?? item.urlString ?? item.previewText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onClosePanel?()
        onTranslateText?(text)
    }

    func togglePin(_ item: ClipboardItemSummary) {
        try? store.togglePin(id: item.id)
        reloadItems()
    }

    func deleteItem(_ item: ClipboardItemSummary) {
        try? store.deleteItem(id: item.id)
        reloadItems()
        refreshStats()
    }

    func clearUnpinned() {
        try? store.clearUnpinned()
        ThumbnailCache.shared.trimAll()
        reloadItems()
        refreshStats()
        showToast("已清空未置顶记录")
    }

    func pruneExpiredNow() {
        let days = config.retentionDays
        let maxCount = config.maxCount
        let store = self.store
        Task.detached(priority: .utility) {
            try? store.pruneExpired(retentionDays: days, maxCount: maxCount)
            await MainActor.run {
                self.reloadItems()
                self.refreshStats()
            }
        }
    }

    func togglePaused() {
        isPaused.toggle()
        monitor?.isPaused = isPaused
    }

    func saveConfig() {
        configStore.save(config)
    }

    func updateShortcut(keyCode: UInt32, modifiers: UInt32) {
        config.shortcutKeyCode = keyCode
        config.shortcutModifiers = modifiers
        saveConfig()
        hotKeyManager?.register(action: .togglePanel, keyCode: keyCode, modifiers: modifiers) { [weak self] in
            self?.onTogglePanel?()
        }
    }

    func updateScreenshotShortcut(keyCode: UInt32, modifiers: UInt32) {
        config.screenshotKeyCode = keyCode
        config.screenshotModifiers = modifiers
        saveConfig()
        hotKeyManager?.register(action: .startScreenshot, keyCode: keyCode, modifiers: modifiers) { [weak self] in
            self?.onStartScreenshot?()
        }
    }

    func updateShowInDock(_ enabled: Bool) {
        config.showInDock = enabled
        saveConfig()
        NSApp.setActivationPolicy(enabled ? .regular : .accessory)
    }

    func updateLaunchAtLogin(_ enabled: Bool) {
        config.launchAtLogin = enabled
        saveConfig()
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                // Ignore if running outside signed .app bundle during dev
            }
        }
    }

    func releaseTransientMemoryOnHide() {
        previewImageItem = nil
        previewTextItem = nil
        ThumbnailCache.shared.trimAll()
        memoryMB = MemoryMetrics.currentFootprintMB()
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    func formattedStorageUsage() -> String {
        ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file)
    }
}
