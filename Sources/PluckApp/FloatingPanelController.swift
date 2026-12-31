import AppKit
import SwiftUI
import PasteCore

final class KeyableGlassPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    private var panel: KeyableGlassPanel?
    private let appState: AppState
    private let panelSize = NSSize(width: 860, height: 560)
    private var keyMonitor: Any?
    private weak var previousFrontApp: NSRunningApplication?
    var onRequestOpenAnalytics: (() -> Void)?
    var onRequestOpenSettings: (() -> Void)?
    var onRequestScreenshot: (() -> Void)?

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousFrontApp = front
        }
        let panel = ensurePanel()
        positionPanel(panel)
        appState.reloadItems()
        appState.selectedItemID = appState.items.first?.id
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
        NotificationCenter.default.post(name: .zijianPastePanelDidShow, object: nil)
    }

    func hide() {
        removeKeyMonitor()
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        if appState.config.autoPasteAfterSelect, NSApp.isActive {
            previousFrontApp?.activate()
        }
        appState.releaseTransientMemoryOnHide()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible, panel.isKeyWindow else {
                return event
            }
            if self.appState.previewImageItem != nil || self.appState.previewTextItem != nil {
                if event.keyCode == 53 {
                    self.appState.previewImageItem = nil
                    self.appState.previewTextItem = nil
                    return nil
                }
                return event
            }

            // Option + 1..9 quick copy
            if event.modifierFlags.contains(.option) {
                let digitMap: [UInt16: Int] = [
                    18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8
                ]
                if let index = digitMap[event.keyCode] {
                    self.appState.copyItemAtIndex(index)
                    return nil
                }
            }

            switch event.keyCode {
            case 126: // Up
                self.appState.moveSelection(delta: -3)
                return nil
            case 125: // Down
                self.appState.moveSelection(delta: 3)
                return nil
            case 123: // Left
                if self.appState.searchQuery.isEmpty {
                    self.appState.moveSelection(delta: -1)
                    return nil
                }
                return event
            case 124: // Right
                if self.appState.searchQuery.isEmpty {
                    self.appState.moveSelection(delta: 1)
                    return nil
                }
                return event
            case 36, 76: // Return / Enter
                if !self.appState.items.isEmpty {
                    self.appState.copySelectedItem()
                    return nil
                }
                return event
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func ensurePanel() -> KeyableGlassPanel {
        if let existing = panel {
            return existing
        }

        let panel = KeyableGlassPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.onEscape = { [weak self] in
            self?.hide()
        }

        let rootView = MainPanelView(
            appState: appState,
            onStartScreenshot: { [weak self] in
                self?.hide()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(90))
                    self?.onRequestScreenshot?()
                }
            },
            onOpenAnalytics: { [weak self] in
                self?.hide()
                self?.onRequestOpenAnalytics?()
            },
            onOpenSettings: { [weak self] in
                self?.hide()
                self?.onRequestOpenSettings?()
            },
            onClose: { [weak self] in
                self?.hide()
            }
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView

        self.panel = panel
        return panel
    }

    private func positionPanel(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let visible = activeScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var origin: NSPoint
        switch appState.config.popupPosition {
        case .screenCenter:
            origin = NSPoint(
                x: visible.midX - panelSize.width / 2,
                y: visible.midY - panelSize.height / 2
            )
        case .nearMouse:
            origin = NSPoint(
                x: mouse.x - panelSize.width / 2,
                y: mouse.y - panelSize.height + 40
            )
        case .rememberLast:
            if let x = appState.config.lastWindowX, let y = appState.config.lastWindowY {
                let candidate = NSPoint(x: x, y: y)
                let rect = NSRect(origin: candidate, size: panelSize)
                if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) {
                    origin = candidate
                } else {
                    origin = NSPoint(x: visible.midX - panelSize.width / 2, y: visible.midY - panelSize.height / 2)
                }
            } else {
                origin = NSPoint(x: visible.midX - panelSize.width / 2, y: visible.midY - panelSize.height / 2)
            }
        }

        // Clamp within screen visible bounds
        origin.x = max(visible.minX + 12, min(origin.x, visible.maxX - panelSize.width - 12))
        origin.y = max(visible.minY + 12, min(origin.y, visible.maxY - panelSize.height - 12))
        panel.setFrameOrigin(origin)
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel, panel.isVisible else { return }
        appState.config.lastWindowX = Double(panel.frame.origin.x)
        appState.config.lastWindowY = Double(panel.frame.origin.y)
        appState.saveConfig()
    }
}

extension Notification.Name {
    static let zijianPastePanelDidShow = Notification.Name("zijianPastePanelDidShow")
}
