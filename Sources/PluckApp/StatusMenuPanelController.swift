import AppKit
import SwiftUI

@MainActor
private final class KeyableStatusPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

@MainActor
final class StatusMenuPanelController: NSObject, NSWindowDelegate {
    private var panel: KeyableStatusPanel?
    private var hostingView: NSHostingView<AnyView>?
    private weak var anchorButton: NSStatusBarButton?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var lastAutoCloseUptime: TimeInterval = 0
    private let fixedWidth: CGFloat = 304

    var isShown: Bool {
        panel?.isVisible ?? false
    }

    func setRootView<Content: View>(_ view: Content) {
        let wrapped = AnyView(view)
        if let hostingView {
            hostingView.rootView = wrapped
        } else {
            let host = NSHostingView(rootView: wrapped)
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.clear.cgColor
            self.hostingView = host
        }
    }

    func toggle(relativeTo button: NSStatusBarButton, onWillShow: () -> Void) {
        if isShown {
            close(fromAutoDismiss: false)
            return
        }
        // Prevent reopen when the same click just dismissed via windowDidResignKey
        if ProcessInfo.processInfo.systemUptime - lastAutoCloseUptime < 0.22 {
            return
        }
        show(relativeTo: button, onWillShow: onWillShow)
    }

    func show(relativeTo button: NSStatusBarButton, onWillShow: () -> Void) {
        self.anchorButton = button
        onWillShow()
        let panel = ensurePanel()
        if let hostingView {
            hostingView.layoutSubtreeIfNeeded()
        }
        let fitHeight = hostingView?.fittingSize.height ?? 320
        let panelSize = NSSize(width: fixedWidth, height: max(180, fitHeight))

        let mouseLoc = NSEvent.mouseLocation
        let screen = button.window?.screen
            ?? NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let origin: NSPoint
        if let screen {
            let fallbackAnchorX = mouseLoc.x
            let fallbackAnchorTopY = screen.visibleFrame.maxY

            var anchorX = fallbackAnchorX
            var anchorTopY = fallbackAnchorTopY

            if let btnWin = button.window {
                let btnRectInWin = button.convert(button.bounds, to: nil)
                let btnRectOnScreen = btnWin.convertToScreen(btnRectInWin)
                let looksValid = btnRectOnScreen.width > 0
                    && btnRectOnScreen.height > 0
                    && screen.frame.intersects(btnRectOnScreen)
                    && btnRectOnScreen.minY >= screen.visibleFrame.maxY - 16
                    && btnRectOnScreen.maxY <= screen.frame.maxY + 8
                if looksValid {
                    anchorX = btnRectOnScreen.midX
                    anchorTopY = min(btnRectOnScreen.minY, screen.visibleFrame.maxY)
                }
            }

            let clampedX = max(
                screen.frame.minX + 8,
                min(anchorX - panelSize.width / 2, screen.frame.maxX - panelSize.width - 8)
            )
            let targetY = max(screen.visibleFrame.minY + 8, anchorTopY - panelSize.height - 6)
            origin = NSPoint(x: round(clampedX), y: round(targetY))
        } else {
            origin = NSPoint(x: mouseLoc.x - panelSize.width / 2, y: mouseLoc.y - panelSize.height - 6)
        }

        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        panel.makeKeyAndOrderFront(nil)
        installDismissMonitors()
    }

    func close(fromAutoDismiss: Bool = false) {
        removeDismissMonitors()
        guard let panel, panel.isVisible else { return }
        if fromAutoDismiss {
            lastAutoCloseUptime = ProcessInfo.processInfo.systemUptime
        }
        panel.orderOut(nil)
    }

    private func ensurePanel() -> KeyableStatusPanel {
        if let panel {
            return panel
        }
        let panel = KeyableStatusPanel(
            contentRect: NSRect(x: 0, y: 0, width: fixedWidth, height: 320),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.delegate = self
        panel.onEscape = { [weak self] in
            self?.close(fromAutoDismiss: false)
        }
        if let hostingView {
            panel.contentView = hostingView
        }
        self.panel = panel
        return panel
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.close(fromAutoDismiss: true)
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if let anchorWindow = self.anchorButton?.window, event.window === anchorWindow {
                return event
            }
            if event.window !== panel {
                self.close(fromAutoDismiss: true)
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        close(fromAutoDismiss: true)
    }
}
