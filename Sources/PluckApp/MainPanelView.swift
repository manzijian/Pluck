import SwiftUI
import AppKit
import PasteCore

struct MainPanelView: View {
    @Bindable var appState: AppState
    let onStartScreenshot: () -> Void
    let onOpenAnalytics: () -> Void
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    @FocusState private var searchFocused: Bool

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        ZStack {
            GlassEffectContainer(spacing: 12) {
                VStack(spacing: 0) {
                    headerBar
                    Divider().opacity(0.25)
                    cardsContent
                }
                .frame(width: 860, height: 560)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }

            if let toast = appState.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.bottom, 18)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .allowsHitTesting(false)
            }

            if let imageItem = appState.previewImageItem {
                ImageLightboxOverlay(
                    item: imageItem,
                    onCopy: {
                        appState.copyItem(imageItem)
                        appState.previewImageItem = nil
                    },
                    onPin: {
                        appState.previewImageItem = nil
                        appState.pinImageToScreen(imageItem)
                    },
                    onOCR: { autoTranslate in
                        appState.previewImageItem = nil
                        appState.ocrImageItem(imageItem, autoTranslate: autoTranslate)
                    },
                    onClose: {
                        appState.previewImageItem = nil
                    }
                )
            }

            if let textPreview = appState.previewTextItem {
                TextLightboxOverlay(
                    summary: textPreview.summary,
                    fullText: textPreview.fullText,
                    onCopy: {
                        appState.copyItem(textPreview.summary)
                        appState.previewTextItem = nil
                    },
                    onTranslate: {
                        appState.previewTextItem = nil
                        appState.onClosePanel?()
                        appState.onTranslateText?(textPreview.fullText)
                    },
                    onClose: {
                        appState.previewTextItem = nil
                    }
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .zijianPastePanelDidShow)) { _ in
            searchFocused = true
        }
        .onChange(of: appState.searchQuery) { _, _ in
            appState.scheduleSearchReload()
        }
        .onChange(of: appState.activeFilter) { _, _ in
            appState.reloadItems()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            // Search capsule
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("搜索…", text: $appState.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                if !appState.searchQuery.isEmpty {
                    Button {
                        appState.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: 250)
            .glassEffect(.regular.interactive(), in: Capsule())

            // Filter capsules
            HStack(spacing: 4) {
                ForEach(ClipboardFilter.allCases) { filter in
                    let isSelected = appState.activeFilter == filter
                    Button {
                        appState.activeFilter = filter
                    } label: {
                        Text(filter.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(.primary.opacity(0.12))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .glassEffect(.regular, in: Capsule())

            Spacer(minLength: 8)

            if appState.isPaused {
                Button {
                    appState.togglePaused()
                } label: {
                    Label("已暂停", systemImage: "pause.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
            }

            Button(action: onStartScreenshot) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .help("截图 (\(appState.config.screenshotShortcutDisplayString))")

            Button(action: onOpenAnalytics) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .help("数据看板")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .help("设置")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var cardsContent: some View {
        Group {
            if appState.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clipboard")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text(appState.searchQuery.isEmpty ? "暂无记录" : "无匹配结果")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(Array(appState.items.enumerated()), id: \.element.id) { index, item in
                                ClipboardCardView(
                                    item: item,
                                    quickIndex: index < 9 ? index + 1 : nil,
                                    isSelected: appState.selectedItemID == item.id,
                                    onCopy: { appState.copyItem(item) },
                                    onCopyPlain: { appState.copyItem(item, plainTextOnly: true) },
                                    onOpenLink: { appState.openLink(item) },
                                    onPreviewImage: { appState.openImagePreview(item) },
                                    onPinImage: { appState.pinImageToScreen(item) },
                                    onOCRImage: { autoTranslate in appState.ocrImageItem(item, autoTranslate: autoTranslate) },
                                    onTranslateText: { appState.translateItem(item) },
                                    onPreviewText: { appState.openTextPreview(item) },
                                    onTogglePin: { appState.togglePin(item) },
                                    onDelete: { appState.deleteItem(item) }
                                )
                                .id(item.id)
                                .onAppear {
                                    appState.loadMoreItemsIfNeeded(currentItem: item)
                                }
                            }
                        }
                        .padding(16)
                    }
                    .scrollIndicators(.automatic)
                    .onChange(of: appState.selectedItemID) { _, newID in
                        if let newID {
                            withAnimation(.easeOut(duration: 0.14)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: appState.activeFilter) { _, _ in
                        if let firstID = appState.items.first?.id {
                            proxy.scrollTo(firstID, anchor: .top)
                        }
                    }
                    .onChange(of: appState.searchQuery) { oldVal, newVal in
                        if newVal.isEmpty && !oldVal.isEmpty, let firstID = appState.items.first?.id {
                            proxy.scrollTo(firstID, anchor: .top)
                        }
                    }
                }
            }
        }
    }
}

private struct ClipboardCardView: View {
    let item: ClipboardItemSummary
    let quickIndex: Int?
    let isSelected: Bool
    let onCopy: () -> Void
    let onCopyPlain: () -> Void
    let onOpenLink: () -> Void
    let onPreviewImage: () -> Void
    let onPinImage: () -> Void
    let onOCRImage: (Bool) -> Void
    let onTranslateText: () -> Void
    let onPreviewText: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            cardHeader
            cardBody
        }
        .padding(11)
        .frame(height: 152, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.primary.opacity(isHovered ? 0.08 : (isSelected ? 0.065 : 0.045)))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.7) : .primary.opacity(isHovered ? 0.16 : 0.08),
                            lineWidth: isSelected ? 1.5 : 1
                        )
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            onCopy()
        }
        .contextMenu {
            Button("复制") { onCopy() }
            if item.type == .code || item.type == .text || item.type == .link {
                Button("纯文本复制") { onCopyPlain() }
                Button("翻译") { onTranslateText() }
            }
            if item.type == .code || item.type == .text {
                Button("查看全文") { onPreviewText() }
            }
            if item.type == .image {
                Button("查看大图") { onPreviewImage() }
                Button("贴到桌面") { onPinImage() }
                Button("识别文字") { onOCRImage(false) }
                Button("识别并翻译") { onOCRImage(true) }
            }
            if item.type == .link {
                Button("在浏览器打开") { onOpenLink() }
            }
            Divider()
            Button(item.isPinned ? "取消置顶" : "置顶") { onTogglePin() }
            Button("删除", role: .destructive) { onDelete() }
        }
    }

    private var cardHeader: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(typeAccentColor)
                .frame(width: 7, height: 7)
            Text(item.sourceAppName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("· \(RelativeTimeFormatter.string(for: item.lastCopiedAt))")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if isHovered {
                if let quickIndex {
                    Text("⌥\(quickIndex)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Button(action: onTogglePin) {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 10))
                        .foregroundStyle(item.isPinned ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)

                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else {
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.accentColor)
                }
                Text(RelativeTimeFormatter.exactTimeString(for: item.lastCopiedAt))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var cardBody: some View {
        switch item.type {
        case .image:
            ZStack(alignment: .bottom) {
                AsyncThumbnailView(path: item.thumbnailPath)
                    .frame(maxWidth: .infinity)
                    .frame(height: 106)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack {
                    Text("\(item.imageWidth)×\(item.imageHeight)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: Capsule())

                    Spacer()

                    if isHovered {
                        Button(action: onPreviewImage) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(.black.opacity(0.65), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
            }

        case .link:
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                Text(item.urlString ?? item.previewText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button(action: onOpenLink) {
                        Label("打开", systemImage: "arrow.up.right")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.glassProminent)
                }
            }

        case .code:
            Text(item.previewText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(7)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

        case .color:
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(hexString: item.hexColor ?? "#38BDF8"))
                    .frame(width: 44, height: 44)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.primary.opacity(0.15), lineWidth: 1)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.hexColor ?? item.title)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("HEX")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .frame(maxHeight: .infinity)

        case .file:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.fill")
                        .foregroundStyle(.secondary)
                    Text(item.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                Text(item.previewText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        case .text:
            Text(item.previewText)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var typeAccentColor: Color {
        switch item.type {
        case .image: return .orange
        case .link: return .blue
        case .code: return .purple
        case .color: return Color(hexString: item.hexColor ?? "#EC4899")
        case .file: return .indigo
        case .text: return .green
        }
    }
}

private struct AsyncThumbnailView: View {
    let path: String?
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                LayerCroppedImageView(image: image)
            } else {
                Rectangle()
                    .fill(.primary.opacity(0.06))
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.tertiary)
                    }
            }
        }
        .task(id: path) {
            guard let path else { return }
            if let loaded = await ThumbnailCache.shared.loadImageAsync(forPath: path) {
                self.image = loaded
            }
        }
    }
}

private struct LayerCroppedImageView: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.contentsGravity = .resizeAspectFill
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.wantsLayer = true
        nsView.layer?.masksToBounds = true
        nsView.layer?.contentsGravity = .resizeAspectFill
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            nsView.layer?.contents = cg
        } else {
            nsView.layer?.contents = image
        }
    }
}

private struct ImageLightboxOverlay: View {
    let item: ClipboardItemSummary
    let onCopy: () -> Void
    let onPin: () -> Void
    let onOCR: (Bool) -> Void
    let onClose: () -> Void
    @State private var fullImage: NSImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.65)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            VStack(spacing: 14) {
                if let fullImage {
                    Image(nsImage: fullImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 740, maxHeight: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    ProgressView()
                        .frame(width: 200, height: 200)
                }

                HStack(spacing: 10) {
                    Text("\(item.imageWidth)×\(item.imageHeight)")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.8))
                    Button("复制图片", action: onCopy)
                        .buttonStyle(.glassProminent)
                    Button("贴到桌面", action: onPin)
                        .buttonStyle(.glass)
                    Button("识别文字") { onOCR(false) }
                        .buttonStyle(.glass)
                    Button("翻译") { onOCR(true) }
                        .buttonStyle(.glass)
                    Button("关闭", action: onClose)
                        .buttonStyle(.glass)
                }
            }
            .padding(20)
        }
        .task(id: item.id) {
            guard let path = item.originalPath else { return }
            let cg = await Task.detached(priority: .userInitiated) {
                ThumbnailCache.decodeCGImage(atPath: path)
            }.value
            if let cg {
                fullImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
    }
}

private struct TextLightboxOverlay: View {
    let summary: ClipboardItemSummary
    let fullText: String
    let onCopy: () -> Void
    let onTranslate: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(summary.sourceAppName)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("翻译", action: onTranslate)
                        .buttonStyle(.glass)
                    Button("复制", action: onCopy)
                        .buttonStyle(.glassProminent)
                    Button("关闭", action: onClose)
                        .buttonStyle(.glass)
                }
                ScrollView {
                    Text(fullText)
                        .font(summary.type == .code ? .system(size: 12, design: .monospaced) : .system(size: 13))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 380)
            }
            .padding(18)
            .frame(width: 640)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}

private extension Color {
    init(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
