import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PinnedImagePanel: NSPanel {
    var onCloseRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCloseRequested?()
    }
}

@MainActor
final class PinnedImageWindowController {
    private var panels: [ObjectIdentifier: PinnedImagePanel] = [:]
    private(set) var areHidden = false
    var onStateChange: ((Int, Bool) -> Void)?

    var count: Int { panels.count }

    func pin(image: NSImage, at screenFrame: NSRect) {
        if areHidden {
            areHidden = false
            for (_, p) in panels { p.orderFrontRegardless() }
        }
        let initialSize = image.size
        let panel = PinnedImagePanel(
            contentRect: NSRect(origin: screenFrame.origin, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let key = ObjectIdentifier(panel)
        let closeAction: () -> Void = { [weak self, weak panel] in
            guard let panel else { return }
            panel.orderOut(nil)
            panel.contentView = nil
            self?.panels.removeValue(forKey: key)
            self?.notifyState()
        }
        panel.onCloseRequested = closeAction

        let contentView = PinnedImageContentView(
            image: image,
            baseSize: initialSize,
            onZoomChange: { [weak panel] newSize in
                guard let panel else { return }
                let oldFrame = panel.frame
                let newOrigin = NSPoint(
                    x: oldFrame.midX - newSize.width / 2,
                    y: oldFrame.midY - newSize.height / 2
                )
                panel.setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
            },
            onClose: closeAction
        )
        panel.contentView = contentView
        panels[key] = panel
        panel.makeKeyAndOrderFront(nil)
        notifyState()
    }

    func toggleHideAll() {
        guard !panels.isEmpty else { return }
        areHidden.toggle()
        for (_, panel) in panels {
            if areHidden {
                panel.orderOut(nil)
            } else {
                panel.orderFrontRegardless()
            }
        }
        notifyState()
    }

    func closeAll() {
        for (_, panel) in panels {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panels.removeAll()
        areHidden = false
        notifyState()
    }

    private func notifyState() {
        onStateChange?(panels.count, areHidden)
    }
}

private final class PinnedImageContentView: NSView {
    private let image: NSImage
    private let baseSize: NSSize
    private var scaleFactor: CGFloat = 1.0
    private let onZoomChange: (NSSize) -> Void
    private let onClose: () -> Void

    init(
        image: NSImage,
        baseSize: NSSize,
        onZoomChange: @escaping (NSSize) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.image = image
        self.baseSize = baseSize
        self.onZoomChange = onZoomChange
        self.onClose = onClose
        super.init(frame: NSRect(origin: .zero, size: baseSize))
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.42).cgColor
        layer?.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? image
        layer?.contentsGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.1 else { return }
        let factor: CGFloat = delta > 0 ? 1.05 : 0.95
        applyScale(scaleFactor * factor)
    }

    override func magnify(with event: NSEvent) {
        applyScale(scaleFactor * (1.0 + event.magnification))
    }

    private func applyScale(_ candidate: CGFloat) {
        scaleFactor = max(0.25, min(4.0, candidate))
        let nextSize = NSSize(
            width: max(48, round(baseSize.width * scaleFactor)),
            height: max(48, round(baseSize.height * scaleFactor))
        )
        onZoomChange(nextSize)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onClose()
            return
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: "复制图片", action: #selector(copyImage), keyEquivalent: "c").target = self
        menu.addItem(withTitle: "保存图片…", action: #selector(saveImage), keyEquivalent: "s").target = self
        menu.addItem(withTitle: "重置大小 (100%)", action: #selector(resetScale), keyEquivalent: "0").target = self
        menu.addItem(.separator())

        let opacityItem = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (title, alpha) in [("100%", 1.0), ("80%", 0.8), ("50%", 0.5)] {
            let item = NSMenuItem(title: title, action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = alpha
            sub.addItem(item)
        }
        opacityItem.submenu = sub
        menu.addItem(opacityItem)

        menu.addItem(.separator())
        menu.addItem(withTitle: "关闭贴图", action: #selector(closePin), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func copyImage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    @objc private func saveImage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd-HHmmss"
        panel.nameFieldStringValue = "Screenshot-\(df.string(from: Date())).png"
        if panel.runModal() == .OK, let url = panel.url,
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
        }
    }

    @objc private func resetScale() {
        applyScale(1.0)
    }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        if let alpha = sender.representedObject as? CGFloat {
            window?.alphaValue = alpha
        }
    }

    @objc private func closePin() {
        onClose()
    }
}
