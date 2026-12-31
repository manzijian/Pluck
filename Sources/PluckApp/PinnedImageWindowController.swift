import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PinnedTextAnnotation {
    var id = UUID()
    var text: String
    var normalizedOrigin: CGPoint
    var color: NSColor
    var fontSize: CGFloat
}

@MainActor
final class PinnedImagePanel: NSPanel {
    var onCloseRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        if let contentView = contentView as? PinnedImageContentView, contentView.hasActiveTextInput {
            contentView.cancelActiveTextField()
            return
        }
        onCloseRequested?()
    }
}

@MainActor
final class PinnedImageWindowController {
    private var panels: [ObjectIdentifier: PinnedImagePanel] = [:]
    private(set) var areHidden = false
    var onStateChange: ((Int, Bool) -> Void)?
    var onOCRImage: ((NSImage, Bool) -> Void)?

    var count: Int { panels.count }
    var activeWindowIDs: Set<CGWindowID> {
        Set(panels.values.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
    }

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
            onOCR: { [weak self] rendered, autoTranslate in
                self?.onOCRImage?(rendered, autoTranslate)
            },
            onClose: closeAction
        )
        panel.contentView = contentView
        panels[key] = panel
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(contentView)
        notifyState()
    }

    func setPassthroughAll(_ enabled: Bool) {
        for panel in panels.values {
            if let contentView = panel.contentView as? PinnedImageContentView {
                contentView.setPassthrough(enabled)
            } else {
                panel.ignoresMouseEvents = enabled
            }
        }
    }

    func resetPassthroughAll() {
        setPassthroughAll(false)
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

@MainActor
fileprivate final class PinnedImageContentView: NSView, NSTextFieldDelegate {
    private let image: NSImage
    private let baseSize: NSSize
    private var scaleFactor: CGFloat = 1.0
    private let onZoomChange: (NSSize) -> Void
    private let onOCR: ((NSImage, Bool) -> Void)?
    private let onClose: () -> Void

    private var annotations: [PinnedTextAnnotation] = []
    private let annotationOverlay = PinnedAnnotationOverlayView()
    private var activeTextField: NSTextField?
    private var editingAnnotationID: UUID?
    private var draggingAnnotationIndex: Int?
    private var dragOffsetInView: CGPoint = .zero
    private var lastRightClickPoint: CGPoint?

    var hasActiveTextInput: Bool { activeTextField != nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        image: NSImage,
        baseSize: NSSize,
        onZoomChange: @escaping (NSSize) -> Void,
        onOCR: ((NSImage, Bool) -> Void)?,
        onClose: @escaping () -> Void
    ) {
        self.image = image
        self.baseSize = baseSize
        self.onZoomChange = onZoomChange
        self.onOCR = onOCR
        self.onClose = onClose
        super.init(frame: NSRect(origin: .zero, size: baseSize))
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.42).cgColor
        layer?.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? image
        layer?.contentsGravity = .resizeAspect

        annotationOverlay.frame = bounds
        annotationOverlay.autoresizingMask = [.width, .height]
        annotationOverlay.onHitTest = { [weak self] pt in
            self?.annotationIndex(at: pt) != nil
        }
        annotationOverlay.onDraw = { [weak self] in
            self?.drawAnnotations()
        }
        annotationOverlay.onMouseDown = { [weak self] event in
            self?.handleOverlayMouseDown(event)
        }
        annotationOverlay.onMouseDragged = { [weak self] event in
            self?.handleOverlayMouseDragged(event)
        }
        annotationOverlay.onMouseUp = { [weak self] _ in
            self?.draggingAnnotationIndex = nil
        }
        addSubview(annotationOverlay)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && activeTextField == nil {
            window?.makeFirstResponder(self)
        }
    }

    func setPassthrough(_ enabled: Bool) {
        window?.ignoresMouseEvents = enabled
        layer?.borderColor = NSColor.white.withAlphaComponent(enabled ? 0.16 : 0.42).cgColor
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        let factor: CGFloat
        if event.hasPreciseScrollingDeltas {
            guard abs(delta) > 0.01 else { return }
            factor = 1.0 + max(-0.08, min(0.08, delta * 0.006))
        } else {
            guard abs(delta) > 0.1 else { return }
            factor = delta > 0 ? 1.06 : 0.94
        }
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
        annotationOverlay.needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let hadTextField = activeTextField != nil
        commitActiveTextFieldIfNeeded()
        window?.makeKey()
        window?.makeFirstResponder(self)
        if hadTextField {
            return
        }
        if event.clickCount == 2 {
            onClose()
            return
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            if activeTextField != nil {
                cancelActiveTextField()
            } else {
                onClose()
            }
            return
        }
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods.isEmpty && chars == "t" {
            let mouseInWindow = window?.mouseLocationOutsideOfEventStream ?? .zero
            let pt = convert(mouseInWindow, from: nil)
            let target = bounds.contains(pt) ? pt : CGPoint(x: max(12, bounds.midX - 90), y: max(12, bounds.midY - 14))
            beginTextInput(at: target)
            return
        }
        if mods == .command {
            switch chars {
            case "z":
                undoLastAnnotation()
                return
            case "c":
                copyImage()
                return
            case "s":
                saveImage()
                return
            case "0":
                resetScale()
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard activeTextField == nil,
              event.modifierFlags.intersection([.command, .control, .option]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z":
            undoLastAnnotation()
            return true
        case "c":
            copyImage()
            return true
        case "s":
            saveImage()
            return true
        case "0":
            resetScale()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        lastRightClickPoint = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        menu.addItem(withTitle: "添加文字 (T)", action: #selector(startTextInputFromMenu), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "复制图片", action: #selector(copyImage), keyEquivalent: "c").target = self
        menu.addItem(withTitle: "保存图片…", action: #selector(saveImage), keyEquivalent: "s").target = self
        menu.addItem(withTitle: "重置大小 (100%)", action: #selector(resetScale), keyEquivalent: "0").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "识别文字 (OCR)", action: #selector(ocrImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "识别并翻译", action: #selector(ocrAndTranslateImage), keyEquivalent: "").target = self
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

        let passthroughItem = NSMenuItem(title: "鼠标穿透", action: #selector(togglePassthrough), keyEquivalent: "")
        passthroughItem.target = self
        passthroughItem.state = (window?.ignoresMouseEvents == true) ? .on : .off
        menu.addItem(passthroughItem)

        menu.addItem(.separator())
        menu.addItem(withTitle: "关闭贴图", action: #selector(closePin), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // MARK: - Text Annotations

    private var currentViewScale: CGFloat {
        bounds.width / max(1, baseSize.width)
    }

    private func annotationIndex(at pt: CGPoint) -> Int? {
        let viewScale = currentViewScale
        for idx in annotations.indices.reversed() {
            let ann = annotations[idx]
            if ann.id == editingAnnotationID { continue }
            let origin = CGPoint(
                x: ann.normalizedOrigin.x * bounds.width,
                y: ann.normalizedOrigin.y * bounds.height
            )
            let font = NSFont.systemFont(ofSize: max(8, ann.fontSize * viewScale), weight: .semibold)
            let textSize = NSAttributedString(string: ann.text, attributes: [.font: font]).size()
            let hitRect = CGRect(origin: origin, size: textSize).insetBy(dx: -6, dy: -4)
            if hitRect.contains(pt) {
                return idx
            }
        }
        return nil
    }

    private func drawAnnotations() {
        let viewScale = currentViewScale
        for ann in annotations where ann.id != editingAnnotationID {
            let origin = CGPoint(
                x: ann.normalizedOrigin.x * bounds.width,
                y: ann.normalizedOrigin.y * bounds.height
            )
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(8, ann.fontSize * viewScale), weight: .semibold),
                .foregroundColor: ann.color
            ]
            NSAttributedString(string: ann.text, attributes: attrs).draw(at: origin)
        }
    }

    private func handleOverlayMouseDown(_ event: NSEvent) {
        commitActiveTextFieldIfNeeded()
        window?.makeKey()
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = annotationIndex(at: pt) else { return }
        if event.clickCount == 2 {
            beginEditingAnnotation(at: idx)
            return
        }
        let ann = annotations[idx]
        let origin = CGPoint(
            x: ann.normalizedOrigin.x * bounds.width,
            y: ann.normalizedOrigin.y * bounds.height
        )
        draggingAnnotationIndex = idx
        dragOffsetInView = CGPoint(x: pt.x - origin.x, y: pt.y - origin.y)
    }

    private func handleOverlayMouseDragged(_ event: NSEvent) {
        guard let idx = draggingAnnotationIndex, annotations.indices.contains(idx) else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let newX = max(0, min(bounds.width - 12, pt.x - dragOffsetInView.x))
        let newY = max(0, min(bounds.height - 12, pt.y - dragOffsetInView.y))
        annotations[idx].normalizedOrigin = CGPoint(
            x: newX / max(1, bounds.width),
            y: newY / max(1, bounds.height)
        )
        annotationOverlay.needsDisplay = true
    }

    private func undoLastAnnotation() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        annotationOverlay.needsDisplay = true
    }

    @objc private func startTextInputFromMenu() {
        let pt = lastRightClickPoint ?? CGPoint(x: max(12, bounds.midX - 90), y: max(12, bounds.midY - 14))
        beginTextInput(at: pt)
    }

    private func beginTextInput(at pt: CGPoint) {
        beginTextInput(initialText: "", originPoint: pt, color: .systemRed, baseFontSize: 16, editingID: nil)
    }

    private func beginEditingAnnotation(at index: Int) {
        guard annotations.indices.contains(index) else { return }
        let ann = annotations[index]
        let origin = CGPoint(
            x: ann.normalizedOrigin.x * bounds.width,
            y: ann.normalizedOrigin.y * bounds.height
        )
        let boxHeight: CGFloat = max(28, round(ann.fontSize * currentViewScale) + 12)
        beginTextInput(
            initialText: ann.text,
            originPoint: CGPoint(x: origin.x - 2, y: origin.y - 4 + boxHeight / 2),
            color: ann.color,
            baseFontSize: ann.fontSize,
            editingID: ann.id
        )
    }

    private func beginTextInput(
        initialText: String,
        originPoint: CGPoint,
        color: NSColor,
        baseFontSize: CGFloat,
        editingID: UUID?
    ) {
        commitActiveTextFieldIfNeeded()
        editingAnnotationID = editingID
        annotationOverlay.needsDisplay = true

        let viewScale = currentViewScale
        let boxWidth = min(220, max(80, bounds.width - 12))
        let boxHeight: CGFloat = max(28, round(baseFontSize * viewScale) + 12)
        let originX = max(4, min(originPoint.x, max(4, bounds.width - boxWidth - 4)))
        let originY = max(4, min(originPoint.y - boxHeight / 2, max(4, bounds.height - boxHeight - 4)))

        let tf = NSTextField(frame: NSRect(x: originX, y: originY, width: boxWidth, height: boxHeight))
        tf.isEditable = true
        tf.isSelectable = true
        tf.isBezeled = false
        tf.drawsBackground = true
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.62)
        tf.textColor = color
        tf.font = .systemFont(ofSize: max(8, baseFontSize * viewScale), weight: .semibold)
        tf.stringValue = initialText
        tf.placeholderAttributedString = NSAttributedString(
            string: "输入文字…",
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.5)
            ]
        )
        tf.focusRingType = .none
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 5
        tf.layer?.borderWidth = 1
        tf.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.9).cgColor
        tf.delegate = self
        tf.target = self
        tf.action = #selector(textInputCommitted(_:))
        addSubview(tf)

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(tf)
        activeTextField = tf
    }

    @objc private func textInputCommitted(_ sender: NSTextField) {
        commitActiveTextFieldIfNeeded()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if !textView.hasMarkedText() {
                commitActiveTextFieldIfNeeded()
                return true
            }
            return false
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelActiveTextField()
            return true
        }
        return false
    }

    fileprivate func cancelActiveTextField() {
        guard let tf = activeTextField else { return }
        tf.removeFromSuperview()
        activeTextField = nil
        editingAnnotationID = nil
        annotationOverlay.needsDisplay = true
        window?.makeFirstResponder(self)
    }

    private func commitActiveTextFieldIfNeeded() {
        guard let tf = activeTextField else { return }
        let value = tf.stringValue.trimmingCharacters(in: .newlines)
        let origin = CGPoint(x: tf.frame.minX + 2, y: tf.frame.minY + 4)
        let normOrigin = CGPoint(
            x: max(0, min(1, origin.x / max(1, bounds.width))),
            y: max(0, min(1, origin.y / max(1, bounds.height)))
        )
        let color = tf.textColor ?? .systemRed
        let editingID = editingAnnotationID
        tf.removeFromSuperview()
        activeTextField = nil
        editingAnnotationID = nil
        window?.makeFirstResponder(self)

        if let editingID, let idx = annotations.firstIndex(where: { $0.id == editingID }) {
            if value.isEmpty {
                annotations.remove(at: idx)
            } else {
                annotations[idx].text = value
                annotations[idx].normalizedOrigin = normOrigin
            }
        } else if !value.isEmpty {
            annotations.append(
                PinnedTextAnnotation(
                    text: value,
                    normalizedOrigin: normOrigin,
                    color: color,
                    fontSize: 16
                )
            )
        }
        annotationOverlay.needsDisplay = true
    }

    private func renderedImage() -> NSImage {
        guard !annotations.isEmpty else { return image }

        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let pixelW = cg?.width ?? max(1, Int(round(baseSize.width * (window?.backingScaleFactor ?? 2.0))))
        let pixelH = cg?.height ?? max(1, Int(round(baseSize.height * (window?.backingScaleFactor ?? 2.0))))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return image
        }

        rep.size = baseSize
        NSGraphicsContext.saveGraphicsState()
        if let baseCtx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = baseCtx
            image.draw(in: NSRect(origin: .zero, size: baseSize))

            let cgCtx = baseCtx.cgContext
            cgCtx.saveGState()
            cgCtx.translateBy(x: 0, y: baseSize.height)
            cgCtx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cgCtx, flipped: true)
            for ann in annotations {
                let origin = CGPoint(
                    x: ann.normalizedOrigin.x * baseSize.width,
                    y: ann.normalizedOrigin.y * baseSize.height
                )
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: ann.fontSize, weight: .semibold),
                    .foregroundColor: ann.color
                ]
                NSAttributedString(string: ann.text, attributes: attrs).draw(at: origin)
            }
            cgCtx.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()

        let composited = NSImage(size: baseSize)
        composited.addRepresentation(rep)
        return composited
    }

    // MARK: - Menu Actions

    @objc private func copyImage() {
        commitActiveTextFieldIfNeeded()
        let img = renderedImage()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([img])
    }

    @objc private func saveImage() {
        commitActiveTextFieldIfNeeded()
        let img = renderedImage()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd-HHmmss"
        panel.nameFieldStringValue = "Screenshot-\(df.string(from: Date())).png"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url,
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
        }
    }

    @objc private func ocrImage() {
        commitActiveTextFieldIfNeeded()
        onOCR?(renderedImage(), false)
    }

    @objc private func ocrAndTranslateImage() {
        commitActiveTextFieldIfNeeded()
        onOCR?(renderedImage(), true)
    }

    @objc private func resetScale() {
        applyScale(1.0)
    }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        if let alpha = sender.representedObject as? CGFloat {
            window?.alphaValue = alpha
        }
    }

    @objc private func togglePassthrough() {
        let next = !(window?.ignoresMouseEvents ?? false)
        setPassthrough(next)
    }

    @objc private func closePin() {
        onClose()
    }
}

@MainActor
private final class PinnedAnnotationOverlayView: NSView {
    var onHitTest: ((CGPoint) -> Bool)?
    var onDraw: (() -> Void)?
    var onMouseDown: ((NSEvent) -> Void)?
    var onMouseDragged: ((NSEvent) -> Void)?
    var onMouseUp: ((NSEvent) -> Void)?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return (onHitTest?(local) == true) ? self : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        onDraw?()
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(event)
    }

    override func mouseDragged(with event: NSEvent) {
        onMouseDragged?(event)
    }

    override func mouseUp(with event: NSEvent) {
        onMouseUp?(event)
    }
}
