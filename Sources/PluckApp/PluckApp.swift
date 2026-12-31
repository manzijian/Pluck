import AppKit
import SwiftUI
import PasteCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var appState: AppState!
    private var panelController: FloatingPanelController!
    private var pinnedController: PinnedImageWindowController!
    private var screenshotController: ScreenshotOverlayController!
    private var ocrTranslateController: OCRTranslateWindowController!
    private var statusItem: NSStatusItem!
    private var statusPanelController = StatusMenuPanelController()
    private var analyticsWindow: NSWindow?
    private var settingsWindow: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        appState = AppState()
        NSApp.setActivationPolicy(appState.config.showInDock ? .regular : .accessory)

        panelController = FloatingPanelController(appState: appState)
        pinnedController = PinnedImageWindowController()
        ocrTranslateController = OCRTranslateWindowController()

        pinnedController.onStateChange = { [weak self] count, hidden in
            self?.appState.pinnedScreenCount = count
            self?.appState.arePinnedScreensHidden = hidden
        }
        pinnedController.onOCRImage = { [weak self] image, autoTranslate in
            self?.ocrTranslateController.presentOCR(from: image, autoTranslate: autoTranslate)
        }

        screenshotController = ScreenshotOverlayController(
            pinnedController: pinnedController,
            onImageCopied: { [weak self] in
                self?.appState.refreshStats()
            },
            onOCRImage: { [weak self] image, autoTranslate in
                self?.ocrTranslateController.presentOCR(from: image, autoTranslate: autoTranslate)
            },
            pinnedWindowIDsProvider: { [weak self] in
                self?.pinnedController.activeWindowIDs ?? []
            }
        )

        panelController.onRequestOpenAnalytics = { [weak self] in
            self?.openAnalyticsWindow()
        }
        panelController.onRequestOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }
        panelController.onRequestScreenshot = { [weak self] in
            self?.screenshotController.startCapture()
        }

        appState.onTogglePanel = { [weak self] in
            self?.panelController.toggle()
        }
        appState.onClosePanel = { [weak self] in
            self?.panelController.hide()
        }
        appState.onStartScreenshot = { [weak self] in
            self?.panelController.hide()
            self?.screenshotController.startCapture()
        }
        appState.onStartDelayedScreenshot = { [weak self] in
            self?.startDelayedCapture()
        }
        appState.onPinImageToScreen = { [weak self] image, frame in
            self?.pinnedController.pin(image: image, at: frame)
        }
        appState.onToggleHidePinnedScreens = { [weak self] in
            self?.pinnedController.toggleHideAll()
        }
        appState.onClearPinnedScreens = { [weak self] in
            self?.pinnedController.closeAll()
        }
        appState.onResetPinnedPassthrough = { [weak self] in
            self?.pinnedController.resetPassthroughAll()
        }
        appState.onOCRImage = { [weak self] image, autoTranslate in
            self?.ocrTranslateController.presentOCR(from: image, autoTranslate: autoTranslate)
        }
        appState.onTranslateText = { [weak self] text in
            self?.ocrTranslateController.presentTranslation(text: text)
        }
        appState.onOpenAnalytics = { [weak self] in
            self?.openAnalyticsWindow()
        }
        appState.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }

        setupStatusBar()
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: "Pluck")
            button.image?.isTemplate = true
            button.action = #selector(handleStatusBarClick(_:))
            button.target = self
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }

        statusPanelController.setRootView(
            MenuBarPopoverView(
                appState: appState,
                onOpenPanel: { [weak self] in self?.panelController.show() },
                onStartScreenshot: { [weak self] in self?.screenshotController.startCapture() },
                onStartDelayedScreenshot: { [weak self] in self?.startDelayedCapture() },
                onOpenAnalytics: { [weak self] in self?.openAnalyticsWindow() },
                onOpenSettings: { [weak self] in self?.openSettingsWindow() },
                onClosePopover: { [weak self] in self?.statusPanelController.close() }
            )
        )
    }

    private func startDelayedCapture() {
        panelController.hide()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            screenshotController.startCapture()
        }
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseDown || event?.type == .rightMouseUp

        if appState.config.menuBarClickMode == .togglePanel && !isRightClick {
            panelController.toggle()
            return
        }

        statusPanelController.toggle(relativeTo: sender) { [weak self] in
            self?.appState.refreshStats()
        }
    }

    private func openAnalyticsWindow() {
        if let win = analyticsWindow {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "数据看板"
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.contentView = NSHostingView(rootView: AnalyticsDashboardView(appState: appState))
        analyticsWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func openSettingsWindow() {
        if let win = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "设置"
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.contentView = NSHostingView(rootView: SettingsView(appState: appState))
        settingsWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if closing === analyticsWindow {
            closing.contentView = nil
            analyticsWindow = nil
        } else if closing === settingsWindow {
            closing.contentView = nil
            settingsWindow = nil
        }
    }
}
