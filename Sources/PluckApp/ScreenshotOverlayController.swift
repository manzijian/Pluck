import AppKit
import SwiftUI
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

struct ScreenshotAnnotation {
    enum Kind {
        case rect(CGRect)
        case ellipse(CGRect)
        case arrow(CGPoint, CGPoint)
        case pen([CGPoint])
        case highlighter([CGPoint])
        case stepNumber(Int, CGPoint)
        case mosaic([CGPoint])
        case text(String, CGPoint)
    }

    var kind: Kind
    var color: NSColor
    var lineWidth: CGFloat
}

@MainActor
final class ScreenshotOverlayPanel: NSPanel {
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
final class ScreenshotOverlayController {
    private var panels: [ScreenshotOverlayPanel] = []
    private let pinnedController: PinnedImageWindowController
    private let pinnedWindowIDsProvider: @MainActor () -> Set<CGWindowID>
    private let onImageCopied: () -> Void
    private let onOCRImage: (NSImage, Bool) -> Void
    private var isCapturing = false

    init(
        pinnedController: PinnedImageWindowController,
        onImageCopied: @escaping () -> Void,
        onOCRImage: @escaping (NSImage, Bool) -> Void,
        pinnedWindowIDsProvider: @escaping @MainActor () -> Set<CGWindowID> = { [] }
    ) {
        self.pinnedController = pinnedController
        self.onImageCopied = onImageCopied
        self.onOCRImage = onOCRImage
        self.pinnedWindowIDsProvider = pinnedWindowIDsProvider
    }

    func startCapture() {
        guard !isCapturing, panels.isEmpty else {
            dismissAll()
            return
        }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            showPermissionAlert()
            return
        }

        isCapturing = true
        Task { @MainActor in
            defer { isCapturing = false }
            do {
                // Fast millisecond-level on-screen window list via WindowServer
                let cgWindowRects = Self.fastVisibleWindowRects()
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let ownBundle = Bundle.main.bundleIdentifier ?? "com.zijian.pluck"
                let ownApps = content.applications.filter { $0.bundleIdentifier == ownBundle }
                let pinnedIDs = pinnedWindowIDsProvider()
                let pinnedSCWindows = content.windows.filter { pinnedIDs.contains(CGWindowID($0.windowID)) }

                let primaryScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main
                let primaryHeight = primaryScreen?.frame.height ?? 900

                struct ScreenTarget: @unchecked Sendable {
                    let displayID: CGDirectDisplayID
                    let screenFrame: NSRect
                    let scale: CGFloat
                    let filter: SCContentFilter
                    let localWindows: [CGRect]
                }

                var targets: [ScreenTarget] = []
                for screen in NSScreen.screens {
                    guard let screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                          let display = content.displays.first(where: { $0.displayID == screenID }) else {
                        continue
                    }

                    let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: pinnedSCWindows)
                    let screenLeftCG = screen.frame.minX
                    let screenTopCG = primaryHeight - screen.frame.maxY
                    let screenBoundsLocal = CGRect(origin: .zero, size: screen.frame.size)

                    let localWindows: [CGRect] = cgWindowRects.compactMap { cgRect in
                        let local = CGRect(
                            x: cgRect.minX - screenLeftCG,
                            y: cgRect.minY - screenTopCG,
                            width: cgRect.width,
                            height: cgRect.height
                        )
                        let clipped = local.intersection(screenBoundsLocal)
                        return clipped.isNull || clipped.width < 20 || clipped.height < 20 ? nil : clipped
                    }

                    targets.append(ScreenTarget(
                        displayID: screenID,
                        screenFrame: screen.frame,
                        scale: screen.backingScaleFactor,
                        filter: filter,
                        localWindows: localWindows
                    ))
                }

                // Parallel capture across all connected displays
                var captured: [(target: ScreenTarget, image: CGImage)] = []
                try await withThrowingTaskGroup(of: (ScreenTarget, CGImage).self) { group in
                    for target in targets {
                        group.addTask {
                            let config = SCStreamConfiguration()
                            config.width = Int(target.screenFrame.width * target.scale)
                            config.height = Int(target.screenFrame.height * target.scale)
                            config.showsCursor = false
                            config.capturesAudio = false
                            let img = try await SCScreenshotManager.captureImage(contentFilter: target.filter, configuration: config)
                            return (target, img)
                        }
                    }
                    for try await result in group {
                        captured.append(result)
                    }
                }

                guard !captured.isEmpty else { return }

                let mouseLoc = NSEvent.mouseLocation
                var keyPanel: ScreenshotOverlayPanel?

                for entry in captured {
                    let screen = entry.target.screenFrame
                    let panel = ScreenshotOverlayPanel(
                        contentRect: screen,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: false
                    )
                    panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
                    panel.animationBehavior = .none
                    panel.isOpaque = false
                    panel.backgroundColor = .clear
                    panel.hasShadow = false
                    panel.hidesOnDeactivate = false
                    panel.acceptsMouseMovedEvents = true
                    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                    panel.setFrame(screen, display: false)
                    panel.onEscape = { [weak self] in
                        self?.dismissAll()
                    }

                    let canvasView = ScreenshotCanvasNSView(
                        frame: NSRect(origin: .zero, size: screen.size),
                        cgImage: entry.image,
                        scale: entry.target.scale,
                        screenFrame: screen,
                        windowRects: entry.target.localWindows,
                        onCopyImage: { [weak self] rendered in
                            self?.writeToPasteboard(rendered)
                            self?.dismissAll()
                        },
                        onOCRImage: { [weak self] rendered, autoTranslate in
                            self?.dismissAll()
                            self?.onOCRImage(rendered, autoTranslate)
                        },
                        onPinImage: { [weak self] rendered, globalRect in
                            self?.pinnedController.pin(image: rendered, at: globalRect)
                            self?.dismissAll()
                        },
                        onSaveImage: { [weak self] rendered in
                            self?.dismissAll()
                            self?.saveWithPanel(rendered)
                        },
                        onCancel: { [weak self] in
                            self?.dismissAll()
                        }
                    )
                    panel.contentView = canvasView
                    canvasView.layoutSubtreeIfNeeded()
                    panels.append(panel)
                    if NSMouseInRect(mouseLoc, screen, false) {
                        keyPanel = panel
                    }
                }

                CATransaction.flush()
                let primaryTarget = keyPanel ?? panels.first
                for panel in panels where panel !== primaryTarget {
                    panel.orderFrontRegardless()
                }
                if let primaryTarget {
                    primaryTarget.makeKeyAndOrderFront(nil)
                    primaryTarget.makeFirstResponder(primaryTarget.contentView)
                }
            } catch {
                dismissAll()
            }
        }
    }

    func dismissAll() {
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panels.removeAll()
    }

    private static func fastVisibleWindowRects() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width > 24, rect.height > 24 else {
                return nil
            }
            return rect
        }
    }

    private func writeToPasteboard(_ image: NSImage) {
        NSPasteboard.general.clearContents()
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let pngData = rep.representation(using: .png, properties: [:]) {
            NSPasteboard.general.setData(pngData, forType: .png)
        } else {
            NSPasteboard.general.writeObjects([image])
        }
        onImageCopied()
    }

    private func saveWithPanel(_ image: NSImage) {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd-HHmmss"
        savePanel.nameFieldStringValue = "Screenshot-\(df.string(from: Date())).png"
        NSApp.activate(ignoringOtherApps: true)
        if savePanel.runModal() == .OK, let url = savePanel.url,
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
        }
    }

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "需要屏幕录制权限"
        alert.informativeText = "请在「系统设置 → 隐私与安全性 → 屏幕录制」中勾选 Pluck。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - 4-Layer Hardware Accelerated Screenshot Canvas

@MainActor
private final class ScreenshotCanvasNSView: NSView, NSTextFieldDelegate {
    private enum Mode {
        case hovering
        case draggingNew(anchor: CGPoint)
        case selected
        case movingSelection(offset: CGPoint)
        case resizing(handle: ResizeHandle, anchorRect: CGRect, startPoint: CGPoint)
        case drawingAnnotation(start: CGPoint, points: [CGPoint])
        case draggingTextAnnotation(index: Int, offset: CGPoint)
    }

    private enum ResizeHandle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private let cgImage: CGImage
    private let pixelData: CFData?
    private let pixelBytes: UnsafePointer<UInt8>?
    private let pixelLength: Int
    private let bytesPerRow: Int

    private let scale: CGFloat
    private let screenFrame: NSRect
    private let windowRects: [CGRect]
    private let toolbarModel = ScreenshotToolbarModel()
    private var toolbarHost: NSHostingView<ScreenshotToolbarView>?
    private var activeTextField: NSTextField?

    // Dedicated CoreAnimation hardware layers (never redraw full-screen image on mouse move!)
    private let backgroundLayer = CALayer()
    private let dimMaskLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let overlayView = ScreenshotVectorOverlayView()
    private let hudView = ScreenshotPassthroughView()
    private let loupeContainerLayer = CALayer()
    private let loupeImageLayer = CALayer()
    private let loupeCrosshairLayer = CAShapeLayer()
    private let loupeTextLayer = CATextLayer()
    private let dimBadgeLayer = CATextLayer()

    private let onCopyImage: (NSImage) -> Void
    private let onOCRImage: (NSImage, Bool) -> Void
    private let onPinImage: (NSImage, NSRect) -> Void
    private let onSaveImage: (NSImage) -> Void
    private let onCancel: () -> Void

    private var mode: Mode = .hovering
    private var mousePoint: CGPoint = .zero
    private var isMouseInside = false
    private var hoveredWindowRect: CGRect?
    private var selectionRect: CGRect?
    private var annotations: [ScreenshotAnnotation] = []
    private var redoAnnotations: [ScreenshotAnnotation] = []
    private var editingTextAnnotationIndex: Int?
    private var cachedMosaicImage: CGImage?
    private var cachedMosaicCols: Int = 0
    private var cachedMosaicRows: Int = 0
    private var nextStepNumber = 1
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        frame: NSRect,
        cgImage: CGImage,
        scale: CGFloat,
        screenFrame: NSRect,
        windowRects: [CGRect],
        onCopyImage: @escaping (NSImage) -> Void,
        onOCRImage: @escaping (NSImage, Bool) -> Void,
        onPinImage: @escaping (NSImage, NSRect) -> Void,
        onSaveImage: @escaping (NSImage) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.cgImage = cgImage
        let data = cgImage.dataProvider?.data
        self.pixelData = data
        self.pixelBytes = data.flatMap { CFDataGetBytePtr($0) }
        self.pixelLength = data.map { CFDataGetLength($0) } ?? 0
        self.bytesPerRow = cgImage.bytesPerRow

        self.scale = scale
        self.screenFrame = screenFrame
        self.windowRects = windowRects
        self.onCopyImage = onCopyImage
        self.onOCRImage = onOCRImage
        self.onPinImage = onPinImage
        self.onSaveImage = onSaveImage
        self.onCancel = onCancel
        super.init(frame: frame)

        wantsLayer = true
        setupHardwareLayers()

        let initialMouse = NSEvent.mouseLocation
        let localX = initialMouse.x - screenFrame.minX
        let localY = screenFrame.maxY - initialMouse.y
        self.mousePoint = CGPoint(x: localX, y: localY)
        self.isMouseInside = NSMouseInRect(initialMouse, screenFrame, false)
        if self.isMouseInside {
            updateHoveredWindow(at: self.mousePoint)
        }
        syncLayers(animatedMask: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupHardwareLayers() {
        guard let root = layer else { return }
        root.isGeometryFlipped = true

        // 1. Static GPU background texture (uploaded once)
        backgroundLayer.frame = bounds
        backgroundLayer.contentsScale = scale
        backgroundLayer.contents = cgImage
        backgroundLayer.contentsGravity = .resize
        root.addSublayer(backgroundLayer)

        // 2. Dim cutout mask layer
        dimMaskLayer.frame = bounds
        dimMaskLayer.contentsScale = scale
        dimMaskLayer.fillRule = .evenOdd
        dimMaskLayer.fillColor = NSColor.black.withAlphaComponent(0.42).cgColor
        root.addSublayer(dimMaskLayer)

        // 3. Vector annotations & handles view (MainActor NSView over static GPU layers)
        overlayView.frame = bounds
        overlayView.autoresizingMask = [.width, .height]
        overlayView.onDraw = { [weak self] ctx in
            self?.drawOverlay(in: ctx)
        }
        addSubview(overlayView)

        // 4. Top HUD view ensuring deterministic Z-order above annotations
        hudView.frame = bounds
        hudView.autoresizingMask = [.width, .height]
        hudView.wantsLayer = true
        hudView.layer?.isGeometryFlipped = true
        addSubview(hudView)
        guard let hudRoot = hudView.layer else { return }

        // 5. Crisp selection border
        borderLayer.frame = bounds
        borderLayer.contentsScale = scale
        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.systemCyan.cgColor
        borderLayer.lineWidth = 1.8
        hudRoot.addSublayer(borderLayer)

        // 6. Dimension pill
        dimBadgeLayer.contentsScale = scale
        dimBadgeLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        dimBadgeLayer.fontSize = 11
        dimBadgeLayer.foregroundColor = NSColor.white.cgColor
        dimBadgeLayer.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        dimBadgeLayer.cornerRadius = 6
        dimBadgeLayer.alignmentMode = .center
        hudRoot.addSublayer(dimBadgeLayer)

        // 7. Pixel-crisp magnifier loupe
        loupeContainerLayer.frame = CGRect(x: 0, y: 0, width: 108, height: 132)
        loupeImageLayer.frame = CGRect(x: 0, y: 0, width: 108, height: 108)
        loupeImageLayer.contentsGravity = .resize
        loupeImageLayer.magnificationFilter = .nearest
        loupeImageLayer.minificationFilter = .nearest
        loupeImageLayer.cornerRadius = 12
        loupeImageLayer.masksToBounds = true
        loupeImageLayer.borderWidth = 1.2
        loupeImageLayer.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor

        let crossPath = CGMutablePath()
        crossPath.move(to: CGPoint(x: 54, y: 0))
        crossPath.addLine(to: CGPoint(x: 54, y: 108))
        crossPath.move(to: CGPoint(x: 0, y: 54))
        crossPath.addLine(to: CGPoint(x: 108, y: 54))
        loupeCrosshairLayer.frame = loupeImageLayer.bounds
        loupeCrosshairLayer.path = crossPath
        loupeCrosshairLayer.strokeColor = NSColor.systemCyan.withAlphaComponent(0.85).cgColor
        loupeCrosshairLayer.lineWidth = 1
        loupeImageLayer.addSublayer(loupeCrosshairLayer)

        loupeTextLayer.frame = CGRect(x: 0, y: 112, width: 108, height: 20)
        loupeTextLayer.contentsScale = scale
        loupeTextLayer.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
        loupeTextLayer.fontSize = 10
        loupeTextLayer.foregroundColor = NSColor.white.cgColor
        loupeTextLayer.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        loupeTextLayer.cornerRadius = 6
        loupeTextLayer.alignmentMode = .center

        loupeContainerLayer.addSublayer(loupeImageLayer)
        loupeContainerLayer.addSublayer(loupeTextLayer)
        hudRoot.addSublayer(loupeContainerLayer)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isMouseInside {
            window?.makeFirstResponder(self)
        }
        NSCursor.crosshair.set()
    }

    // MARK: - Mouse & Keyboard

    override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        let pt = convert(event.locationInWindow, from: nil)
        mousePoint = pt
        if case .hovering = mode {
            if window?.isKeyWindow != true {
                window?.makeKey()
                window?.makeFirstResponder(self)
            }
            NSCursor.crosshair.set()
            updateHoveredWindow(at: pt)
            syncLayers(animatedMask: false)
        }
    }

    override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        if case .hovering = mode {
            hoveredWindowRect = nil
            syncLayers(animatedMask: false)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mousePoint = pt
        if case .hovering = mode {
            updateHoveredWindow(at: pt)
            syncLayers(animatedMask: false)
        } else if case .selected = mode {
            updateCursor(at: pt)
        }
    }

    override func mouseDown(with event: NSEvent) {
        commitActiveTextFieldIfNeeded()
        let pt = convert(event.locationInWindow, from: nil)
        mousePoint = pt

        switch mode {
        case .hovering:
            hideToolbar()
            mode = .draggingNew(anchor: pt)

        case .selected:
            guard let sel = selectionRect else { return }

            if toolbarModel.activeTool == .select {
                if let handle = handleHitTest(at: pt, in: sel) {
                    hideToolbar()
                    mode = .resizing(handle: handle, anchorRect: sel, startPoint: pt)
                    syncLayers(animatedMask: false)
                    return
                }
                if let textIdx = textAnnotationHitTest(at: pt) {
                    if event.clickCount == 2 {
                        beginEditingTextAnnotation(at: textIdx)
                    } else if case .text(_, let origin) = annotations[textIdx].kind {
                        mode = .draggingTextAnnotation(index: textIdx, offset: CGPoint(x: pt.x - origin.x, y: pt.y - origin.y))
                    }
                    return
                }
                if event.clickCount == 2 && sel.contains(pt) {
                    confirmCopy()
                    return
                }
                if sel.contains(pt) {
                    hideToolbar()
                    mode = .movingSelection(offset: CGPoint(x: pt.x - sel.minX, y: pt.y - sel.minY))
                    syncLayers(animatedMask: false)
                    return
                }
                return
            }

            if toolbarModel.activeTool == .text {
                if let textIdx = textAnnotationHitTest(at: pt) {
                    if event.clickCount == 2 {
                        beginEditingTextAnnotation(at: textIdx)
                    } else if case .text(_, let origin) = annotations[textIdx].kind {
                        mode = .draggingTextAnnotation(index: textIdx, offset: CGPoint(x: pt.x - origin.x, y: pt.y - origin.y))
                    }
                    return
                }
                guard sel.contains(pt) else { return }
                beginTextInput(at: pt)
                return
            }

            guard sel.contains(pt) else { return }
            if toolbarModel.activeTool == .stepNumber {
                annotations.append(ScreenshotAnnotation(kind: .stepNumber(nextStepNumber, pt), color: toolbarModel.strokeColor, lineWidth: 2))
                redoAnnotations.removeAll()
                nextStepNumber += 1
                toolbarModel.canUndo = true
                overlayView.needsDisplay = true
                return
            }
            mode = .drawingAnnotation(start: pt, points: [pt])

        default:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        mousePoint = pt

        switch mode {
        case .draggingNew(let anchor):
            let rect = normalizedRect(from: anchor, to: pt)
            if rect.width >= 4 || rect.height >= 4 {
                selectionRect = rect
            }
            syncLayers(animatedMask: false)

        case .movingSelection(let offset):
            guard var sel = selectionRect else { return }
            sel.origin.x = max(0, min(bounds.width - sel.width, pt.x - offset.x))
            sel.origin.y = max(0, min(bounds.height - sel.height, pt.y - offset.y))
            selectionRect = sel
            syncLayers(animatedMask: false)

        case .resizing(let handle, let anchorRect, let startPt):
            let dx = pt.x - startPt.x
            let dy = pt.y - startPt.y
            selectionRect = resizedRect(anchorRect, handle: handle, dx: dx, dy: dy)
            syncLayers(animatedMask: false)

        case .drawingAnnotation(let start, var points):
            points.append(pt)
            mode = .drawingAnnotation(start: start, points: points)
            overlayView.needsDisplay = true

        case .draggingTextAnnotation(let index, let offset):
            guard annotations.indices.contains(index),
                  case .text(let str, _) = annotations[index].kind else { break }
            var nextOrigin = CGPoint(x: pt.x - offset.x, y: pt.y - offset.y)
            if let sel = selectionRect {
                nextOrigin.x = max(sel.minX, min(max(sel.minX, sel.maxX - 16), nextOrigin.x))
                nextOrigin.y = max(sel.minY, min(max(sel.minY, sel.maxY - 16), nextOrigin.y))
            }
            annotations[index].kind = .text(str, nextOrigin)
            overlayView.needsDisplay = true

        default:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        mousePoint = pt

        switch mode {
        case .draggingNew(let anchor):
            let dragged = normalizedRect(from: anchor, to: pt)
            if dragged.width < 6 && dragged.height < 6 {
                if let hovered = hoveredWindowRect {
                    selectionRect = hovered
                    mode = .selected
                    showToolbar()
                } else {
                    mode = .hovering
                }
            } else {
                selectionRect = dragged
                mode = .selected
                showToolbar()
            }
            syncLayers(animatedMask: false)

        case .movingSelection, .resizing:
            mode = .selected
            showToolbar()
            syncLayers(animatedMask: false)

        case .drawingAnnotation(let start, let points):
            commitAnnotation(start: start, end: pt, points: points)
            mode = .selected
            overlayView.needsDisplay = true

        case .draggingTextAnnotation:
            mode = .selected
            overlayView.needsDisplay = true

        default:
            break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if selectionRect != nil {
            resetToHovering()
        } else {
            onCancel()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onCancel()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if selectionRect != nil {
                confirmCopy()
            }
            return
        }

        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if event.modifierFlags.contains(.command) {
            if chars == "z" {
                if event.modifierFlags.contains(.shift) {
                    redoLastAnnotation()
                } else {
                    undoLastAnnotation()
                }
                return
            }
            if chars == "s" && selectionRect != nil {
                confirmSave()
                return
            }
        }

        if chars == "c" && selectionRect == nil {
            if let hex = sampledHexColor(at: mousePoint) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hex, forType: .string)
                onCancel()
            }
            return
        }

        if chars == "t" && selectionRect != nil {
            confirmPin()
            return
        }
        if chars == "o" && selectionRect != nil {
            confirmOCR(autoTranslate: false)
            return
        }
        if chars == "w" && selectionRect != nil {
            confirmOCR(autoTranslate: true)
            return
        }
    }

    // MARK: - Hardware Layer Sync

    private func syncLayers(animatedMask: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let activeRect = selectionRect ?? hoveredWindowRect
        let maskPath = CGMutablePath()
        maskPath.addRect(bounds)
        if let activeRect {
            maskPath.addRect(activeRect)
        }
        dimMaskLayer.path = maskPath

        if let activeRect {
            borderLayer.isHidden = false
            borderLayer.path = CGPath(rect: activeRect, transform: nil)

            let pxW = Int(round(activeRect.width * scale))
            let pxH = Int(round(activeRect.height * scale))
            let text = " \(pxW) × \(pxH) "
            dimBadgeLayer.isHidden = false
            dimBadgeLayer.string = text
            let badgeW: CGFloat = max(78, CGFloat(text.count) * 7.2 + 8)
            let badgeH: CGFloat = 20
            let badgeY = activeRect.minY > 28 ? activeRect.minY - badgeH - 6 : activeRect.minY + 8
            let badgeX = max(8, min(bounds.width - badgeW - 8, activeRect.minX))
            dimBadgeLayer.frame = CGRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)
        } else {
            borderLayer.isHidden = true
            dimBadgeLayer.isHidden = true
        }

        // Magnifier loupe (subimage patch cropped upright around cursor)
        let showLoupe: Bool
        switch mode {
        case .hovering:
            showLoupe = isMouseInside
        case .draggingNew, .resizing:
            showLoupe = true
        default:
            showLoupe = false
        }

        if showLoupe {
            loupeContainerLayer.isHidden = false
            let offset: CGFloat = 18
            var lx = mousePoint.x + offset
            var ly = mousePoint.y + offset
            if lx + 116 > bounds.width { lx = mousePoint.x - 108 - offset }
            if ly + 140 > bounds.height { ly = mousePoint.y - 132 - offset }
            loupeContainerLayer.frame.origin = CGPoint(x: lx, y: ly)

            let sampleRadiusPx = 9.0 * scale
            let cx = mousePoint.x * scale
            let cy = mousePoint.y * scale
            let patchRect = CGRect(
                x: max(0, min(CGFloat(cgImage.width) - sampleRadiusPx * 2, cx - sampleRadiusPx)),
                y: max(0, min(CGFloat(cgImage.height) - sampleRadiusPx * 2, cy - sampleRadiusPx)),
                width: sampleRadiusPx * 2,
                height: sampleRadiusPx * 2
            )
            if let patch = cgImage.cropping(to: patchRect) {
                loupeImageLayer.contents = patch
            }

            if let hex = sampledHexColor(at: mousePoint) {
                loupeTextLayer.string = "\(hex) · C"
            }
        } else {
            loupeContainerLayer.isHidden = true
        }

        CATransaction.commit()
        overlayView.needsDisplay = true
    }

    // MARK: - Overlay Vector & Annotation Drawing (Only handles + annotations, NEVER background image)

    func drawOverlay(in ctx: CGContext) {
        if let sel = selectionRect {
            ctx.saveGState()
            ctx.clip(to: sel)
            for (idx, ann) in annotations.enumerated() {
                if idx == editingTextAnnotationIndex { continue }
                drawAnnotation(ann, in: ctx)
            }
            if case .drawingAnnotation(let start, let points) = mode, let last = points.last {
                if let previewAnn = makeAnnotation(start: start, end: last, points: points) {
                    drawAnnotation(previewAnn, in: ctx)
                }
            }
            ctx.restoreGState()
            drawResizeHandles(around: sel, in: ctx)
        }
    }

    private func drawResizeHandles(around rect: CGRect, in ctx: CGContext) {
        let size: CGFloat = 7
        for handle in ResizeHandle.allCases {
            let pt = point(for: handle, in: rect)
            let box = CGRect(x: pt.x - size / 2, y: pt.y - size / 2, width: size, height: size)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: box)
            ctx.setStrokeColor(NSColor.systemCyan.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: box)
        }
    }

    private func drawAnnotation(_ ann: ScreenshotAnnotation, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(ann.color.cgColor)
        ctx.setFillColor(ann.color.cgColor)
        ctx.setLineWidth(ann.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch ann.kind {
        case .rect(let r):
            ctx.stroke(r)

        case .ellipse(let r):
            ctx.strokeEllipse(in: r)

        case .arrow(let start, let end):
            drawArrow(from: start, to: end, lineWidth: ann.lineWidth, in: ctx)

        case .pen(let pts):
            guard pts.count > 1 else { break }
            ctx.beginPath()
            ctx.move(to: pts[0])
            for p in pts.dropFirst() { ctx.addLine(to: p) }
            ctx.strokePath()

        case .highlighter(let pts):
            guard pts.count > 1 else { break }
            ctx.setStrokeColor(ann.color.withAlphaComponent(0.38).cgColor)
            ctx.setLineWidth(16)
            ctx.beginPath()
            ctx.move(to: pts[0])
            for p in pts.dropFirst() { ctx.addLine(to: p) }
            ctx.strokePath()

        case .stepNumber(let num, let center):
            let r: CGFloat = 12
            let circleRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.fillEllipse(in: circleRect)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .bold),
                .foregroundColor: ann.color == .white ? NSColor.black : NSColor.white
            ]
            let s = NSAttributedString(string: "\(num)", attributes: attrs)
            let tSize = s.size()
            s.draw(at: CGPoint(x: center.x - tSize.width / 2, y: center.y - tSize.height / 2))

        case .mosaic(let pts):
            drawMosaic(along: pts, blockSize: 12, in: ctx)

        case .text(let str, let origin):
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: ann.color
            ]
            NSAttributedString(string: str, attributes: attrs).draw(at: origin)
        }
        ctx.restoreGState()
    }

    private func drawArrow(from start: CGPoint, to end: CGPoint, lineWidth: CGFloat, in ctx: CGContext) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLen: CGFloat = 14 + lineWidth
        let spread: CGFloat = .pi / 6

        ctx.beginPath()
        ctx.move(to: start)
        ctx.addLine(to: end)
        ctx.strokePath()

        let p1 = CGPoint(x: end.x - headLen * cos(angle - spread), y: end.y - headLen * sin(angle - spread))
        let p2 = CGPoint(x: end.x - headLen * cos(angle + spread), y: end.y - headLen * sin(angle + spread))
        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: p1)
        ctx.addLine(to: p2)
        ctx.closePath()
        ctx.fillPath()
    }

    private func drawMosaic(along pts: [CGPoint], blockSize: CGFloat, in ctx: CGContext) {
        guard let mosaicImg = ensureMosaicImage(blockSize: blockSize) else { return }
        let cols = cachedMosaicCols
        let rows = cachedMosaicRows
        guard cols > 0, rows > 0 else { return }

        var rects: [CGRect] = []
        var visited: Set<Int> = []
        for p in pts {
            for dx in stride(from: -blockSize, through: blockSize, by: blockSize) {
                for dy in stride(from: -blockSize, through: blockSize, by: blockSize) {
                    let col = Int(floor((p.x + dx) / blockSize))
                    let row = Int(floor((p.y + dy) / blockSize))
                    guard col >= 0, col < cols, row >= 0, row < rows else { continue }
                    let key = row * cols + col
                    guard visited.insert(key).inserted else { continue }
                    rects.append(CGRect(
                        x: CGFloat(col) * blockSize,
                        y: CGFloat(row) * blockSize,
                        width: blockSize,
                        height: blockSize
                    ))
                }
            }
        }
        guard !rects.isEmpty else { return }

        let fullGridW = CGFloat(cols) * blockSize
        let fullGridH = CGFloat(rows) * blockSize
        ctx.saveGState()
        ctx.clip(to: rects)
        ctx.interpolationQuality = .none
        ctx.translateBy(x: 0, y: fullGridH)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(mosaicImg, in: CGRect(x: 0, y: 0, width: fullGridW, height: fullGridH))
        ctx.restoreGState()
    }

    private func ensureMosaicImage(blockSize: CGFloat) -> CGImage? {
        if let cachedMosaicImage { return cachedMosaicImage }
        guard bounds.width > 0, bounds.height > 0, blockSize > 0 else { return nil }

        let cols = max(1, Int(ceil(bounds.width / blockSize)))
        let rows = max(1, Int(ceil(bounds.height / blockSize)))
        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let mosaicCtx = CGContext(
            data: nil,
            width: cols,
            height: rows,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        mosaicCtx.interpolationQuality = .medium
        let gridWidthPts = bounds.width / blockSize
        let gridHeightPts = bounds.height / blockSize
        mosaicCtx.draw(
            cgImage,
            in: CGRect(
                x: 0,
                y: CGFloat(rows) - gridHeightPts,
                width: gridWidthPts,
                height: gridHeightPts
            )
        )

        guard let img = mosaicCtx.makeImage() else { return nil }
        cachedMosaicCols = cols
        cachedMosaicRows = rows
        cachedMosaicImage = img
        return img
    }

    // MARK: - Actions & Export

    private func makeAnnotation(start: CGPoint, end: CGPoint, points: [CGPoint]) -> ScreenshotAnnotation? {
        let color = toolbarModel.strokeColor
        switch toolbarModel.activeTool {
        case .rect:
            return ScreenshotAnnotation(kind: .rect(normalizedRect(from: start, to: end)), color: color, lineWidth: 2.5)
        case .ellipse:
            return ScreenshotAnnotation(kind: .ellipse(normalizedRect(from: start, to: end)), color: color, lineWidth: 2.5)
        case .arrow:
            return ScreenshotAnnotation(kind: .arrow(start, end), color: color, lineWidth: 2.8)
        case .pen:
            return ScreenshotAnnotation(kind: .pen(points), color: color, lineWidth: 2.8)
        case .highlighter:
            return ScreenshotAnnotation(kind: .highlighter(points), color: color, lineWidth: 16)
        case .mosaic:
            return ScreenshotAnnotation(kind: .mosaic(points), color: color, lineWidth: 12)
        case .select, .text, .stepNumber:
            return nil
        }
    }

    private func commitAnnotation(start: CGPoint, end: CGPoint, points: [CGPoint]) {
        if let ann = makeAnnotation(start: start, end: end, points: points) {
            annotations.append(ann)
            redoAnnotations.removeAll()
            toolbarModel.canUndo = !annotations.isEmpty
        }
    }

    private func undoLastAnnotation() {
        guard let last = annotations.popLast() else { return }
        if case .stepNumber = last.kind {
            nextStepNumber = max(1, nextStepNumber - 1)
        }
        redoAnnotations.append(last)
        toolbarModel.canUndo = !annotations.isEmpty
        overlayView.needsDisplay = true
    }

    private func redoLastAnnotation() {
        guard let restored = redoAnnotations.popLast() else { return }
        if case .stepNumber(let num, _) = restored.kind {
            nextStepNumber = max(nextStepNumber, num + 1)
        }
        annotations.append(restored)
        toolbarModel.canUndo = !annotations.isEmpty
        overlayView.needsDisplay = true
    }

    private func textAnnotationHitTest(at pt: CGPoint) -> Int? {
        let font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        for idx in annotations.indices.reversed() {
            if idx == editingTextAnnotationIndex { continue }
            if case .text(let str, let origin) = annotations[idx].kind {
                let size = NSAttributedString(string: str, attributes: attrs).size()
                let hitRect = CGRect(origin: origin, size: size).insetBy(dx: -6, dy: -4)
                if hitRect.contains(pt) {
                    return idx
                }
            }
        }
        return nil
    }

    private func beginTextInput(at pt: CGPoint) {
        openTextField(initialText: "", originPoint: CGPoint(x: pt.x, y: pt.y - 14), color: toolbarModel.strokeColor, editingIndex: nil)
    }

    private func beginEditingTextAnnotation(at index: Int) {
        guard annotations.indices.contains(index),
              case .text(let str, let origin) = annotations[index].kind else { return }
        openTextField(
            initialText: str,
            originPoint: CGPoint(x: origin.x - 2, y: origin.y - 4),
            color: annotations[index].color,
            editingIndex: index
        )
    }

    private func openTextField(initialText: String, originPoint: CGPoint, color: NSColor, editingIndex: Int?) {
        commitActiveTextFieldIfNeeded()
        editingTextAnnotationIndex = editingIndex
        overlayView.needsDisplay = true

        let boxWidth: CGFloat = 220
        let boxHeight: CGFloat = 28
        var originX = originPoint.x
        var originY = originPoint.y
        if let sel = selectionRect {
            originX = max(sel.minX + 4, min(originX, max(sel.minX + 4, sel.maxX - boxWidth - 4)))
            originY = max(sel.minY + 4, min(originY, max(sel.minY + 4, sel.maxY - boxHeight - 4)))
        }

        let tf = NSTextField(frame: NSRect(x: originX, y: originY, width: boxWidth, height: boxHeight))
        tf.isEditable = true
        tf.isSelectable = true
        tf.isBezeled = false
        tf.drawsBackground = true
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.58)
        tf.textColor = color
        tf.font = .systemFont(ofSize: 16, weight: .semibold)
        tf.stringValue = initialText
        tf.placeholderAttributedString = NSAttributedString(
            string: "输入文字…",
            attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .regular),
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

        // AppKit field editor / IME (TSM) requires app activation to accept typed characters cleanly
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

    private func cancelActiveTextField() {
        guard let tf = activeTextField else { return }
        tf.removeFromSuperview()
        activeTextField = nil
        editingTextAnnotationIndex = nil
        overlayView.needsDisplay = true
        window?.makeFirstResponder(self)
    }

    private func commitActiveTextFieldIfNeeded() {
        guard let tf = activeTextField else { return }
        let value = tf.stringValue.trimmingCharacters(in: .newlines)
        let origin = CGPoint(x: tf.frame.minX + 2, y: tf.frame.minY + 4)
        let editIdx = editingTextAnnotationIndex
        tf.removeFromSuperview()
        activeTextField = nil
        editingTextAnnotationIndex = nil
        window?.makeFirstResponder(self)

        if let editIdx, annotations.indices.contains(editIdx) {
            if value.isEmpty {
                annotations.remove(at: editIdx)
            } else {
                annotations[editIdx].kind = .text(value, origin)
            }
            redoAnnotations.removeAll()
            toolbarModel.canUndo = !annotations.isEmpty
            overlayView.needsDisplay = true
        } else if !value.isEmpty {
            annotations.append(ScreenshotAnnotation(kind: .text(value, origin), color: toolbarModel.strokeColor, lineWidth: 1))
            redoAnnotations.removeAll()
            toolbarModel.canUndo = true
            overlayView.needsDisplay = true
        }
    }

    private func confirmCopy() {
        commitActiveTextFieldIfNeeded()
        guard let img = renderCroppedImage() else { return }
        onCopyImage(img)
    }

    private func confirmOCR(autoTranslate: Bool) {
        commitActiveTextFieldIfNeeded()
        guard let img = renderCroppedImage() else { return }
        onOCRImage(img, autoTranslate)
    }

    private func confirmPin() {
        commitActiveTextFieldIfNeeded()
        guard let sel = selectionRect, let img = renderCroppedImage() else { return }
        let globalOrigin = NSPoint(
            x: screenFrame.minX + sel.minX,
            y: screenFrame.maxY - sel.maxY
        )
        onPinImage(img, NSRect(origin: globalOrigin, size: sel.size))
    }

    private func confirmSave() {
        commitActiveTextFieldIfNeeded()
        guard let img = renderCroppedImage() else { return }
        onSaveImage(img)
    }

    private func renderCroppedImage() -> NSImage? {
        guard let sel = selectionRect, sel.width >= 2, sel.height >= 2 else { return nil }
        let pixelRect = CGRect(
            x: sel.minX * scale,
            y: sel.minY * scale,
            width: sel.width * scale,
            height: sel.height * scale
        )
        guard let cropped = cgImage.cropping(to: pixelRect) else { return nil }

        let pixelW = Int(pixelRect.width)
        let pixelH = Int(pixelRect.height)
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
            return NSImage(cgImage: cropped, size: sel.size)
        }

        rep.size = sel.size
        NSGraphicsContext.saveGraphicsState()
        let gCtx = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current = gCtx
        if let cgCtx = gCtx?.cgContext {
            cgCtx.draw(cropped, in: CGRect(origin: .zero, size: sel.size))
            cgCtx.translateBy(x: 0, y: sel.height)
            cgCtx.scaleBy(x: 1, y: -1)
            cgCtx.translateBy(x: -sel.minX, y: -sel.minY)
            for ann in annotations {
                drawAnnotation(ann, in: cgCtx)
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let finalImage = NSImage(size: sel.size)
        finalImage.addRepresentation(rep)
        return finalImage
    }

    // MARK: - Toolbar Layout

    private func showToolbar() {
        guard let sel = selectionRect else { return }
        if toolbarHost == nil {
            let view = ScreenshotToolbarView(
                model: toolbarModel,
                onUndo: { [weak self] in self?.undoLastAnnotation() },
                onOCR: { [weak self] in self?.confirmOCR(autoTranslate: false) },
                onOCRTranslate: { [weak self] in self?.confirmOCR(autoTranslate: true) },
                onPin: { [weak self] in self?.confirmPin() },
                onSave: { [weak self] in self?.confirmSave() },
                onCancel: { [weak self] in self?.onCancel() },
                onConfirm: { [weak self] in self?.confirmCopy() }
            )
            let host = NSHostingView(rootView: view)
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.clear.cgColor
            addSubview(host)
            toolbarHost = host
        }

        guard let host = toolbarHost else { return }
        host.isHidden = false
        let size = host.fittingSize
        var tx = sel.maxX - size.width
        tx = max(10, min(bounds.width - size.width - 10, tx))
        var ty = sel.maxY + 8
        if ty + size.height > bounds.height - 10 {
            ty = sel.minY - size.height - 8
            if ty < 10 {
                ty = sel.maxY - size.height - 10
            }
        }
        host.frame = CGRect(origin: CGPoint(x: tx, y: ty), size: size)
    }

    private func hideToolbar() {
        toolbarHost?.isHidden = true
    }

    private func resetToHovering() {
        commitActiveTextFieldIfNeeded()
        hideToolbar()
        selectionRect = nil
        annotations.removeAll()
        redoAnnotations.removeAll()
        editingTextAnnotationIndex = nil
        nextStepNumber = 1
        toolbarModel.canUndo = false
        toolbarModel.activeTool = .select
        mode = .hovering
        updateHoveredWindow(at: mousePoint)
        syncLayers(animatedMask: false)
    }

    // MARK: - Geometry & Zero-Copy Pixel Sampling

    private func updateHoveredWindow(at pt: CGPoint) {
        hoveredWindowRect = windowRects.first(where: { $0.contains(pt) })
    }

    private func clampToBounds(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(bounds.width, pt.x)), y: max(0, min(bounds.height, pt.y)))
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func point(for handle: ResizeHandle, in r: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: r.minX, y: r.minY)
        case .top: return CGPoint(x: r.midX, y: r.minY)
        case .topRight: return CGPoint(x: r.maxX, y: r.minY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .bottom: return CGPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .left: return CGPoint(x: r.minX, y: r.midY)
        }
    }

    private func handleHitTest(at pt: CGPoint, in rect: CGRect) -> ResizeHandle? {
        for handle in ResizeHandle.allCases {
            let hp = point(for: handle, in: rect)
            if hypot(pt.x - hp.x, pt.y - hp.y) <= 9 {
                return handle
            }
        }
        return nil
    }

    private func resizedRect(_ r: CGRect, handle: ResizeHandle, dx: CGFloat, dy: CGFloat) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        switch handle {
        case .topLeft: minX += dx; minY += dy
        case .top: minY += dy
        case .topRight: maxX += dx; minY += dy
        case .right: maxX += dx
        case .bottomRight: maxX += dx; maxY += dy
        case .bottom: maxY += dy
        case .bottomLeft: minX += dx; maxY += dy
        case .left: minX += dx
        }
        let clampedMinX = max(0, min(minX, maxX - 10))
        let clampedMaxX = min(bounds.width, max(maxX, clampedMinX + 10))
        let clampedMinY = max(0, min(minY, maxY - 10))
        let clampedMaxY = min(bounds.height, max(maxY, clampedMinY + 10))
        return CGRect(x: clampedMinX, y: clampedMinY, width: clampedMaxX - clampedMinX, height: clampedMaxY - clampedMinY)
    }

    private func updateCursor(at pt: CGPoint) {
        guard let sel = selectionRect else {
            NSCursor.crosshair.set()
            return
        }
        if (toolbarModel.activeTool == .select || toolbarModel.activeTool == .text),
           textAnnotationHitTest(at: pt) != nil {
            NSCursor.openHand.set()
            return
        }
        if toolbarModel.activeTool != .select {
            NSCursor.crosshair.set()
            return
        }
        if handleHitTest(at: pt, in: sel) != nil {
            NSCursor.crosshair.set()
        } else if sel.contains(pt) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func sampledNSColor(at pt: CGPoint) -> NSColor? {
        guard let bytes = pixelBytes else { return nil }
        let px = Int(max(0, min(CGFloat(cgImage.width - 1), pt.x * scale)))
        let py = Int(max(0, min(CGFloat(cgImage.height - 1), pt.y * scale)))
        let offset = py * bytesPerRow + px * 4
        guard offset + 3 < pixelLength else { return nil }
        let b = CGFloat(bytes[offset]) / 255.0
        let g = CGFloat(bytes[offset + 1]) / 255.0
        let r = CGFloat(bytes[offset + 2]) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    private func sampledHexColor(at pt: CGPoint) -> String? {
        guard let c = sampledNSColor(at: pt)?.usingColorSpace(.sRGB) else { return nil }
        let r = Int(round(c.redComponent * 255))
        let g = Int(round(c.greenComponent * 255))
        let b = Int(round(c.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

@MainActor
private final class ScreenshotVectorOverlayView: NSView {
    var onDraw: ((CGContext) -> Void)?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        onDraw?(ctx)
    }
}

@MainActor
private final class ScreenshotPassthroughView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
