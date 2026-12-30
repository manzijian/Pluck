import SwiftUI
import AppKit

enum ScreenshotTool: String, CaseIterable, Identifiable {
    case select
    case rect
    case ellipse
    case arrow
    case pen
    case stepNumber
    case highlighter
    case mosaic
    case text

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .select: return "cursorarrow"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.line"
        case .stepNumber: return "1.circle"
        case .highlighter: return "highlighter"
        case .mosaic: return "square.grid.3x3.fill"
        case .text: return "textformat"
        }
    }

    var label: String {
        switch self {
        case .select: return "选区"
        case .rect: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .stepNumber: return "序号"
        case .highlighter: return "荧光笔"
        case .mosaic: return "马赛克"
        case .text: return "文字"
        }
    }
}

@Observable
@MainActor
final class ScreenshotToolbarModel {
    var activeTool: ScreenshotTool = .select
    var strokeColor: NSColor = .systemRed
    var canUndo: Bool = false

    static let palette: [NSColor] = [
        .systemRed,
        .systemOrange,
        .systemBlue,
        .systemGreen,
        .white,
        .black
    ]
}

struct ScreenshotToolbarView: View {
    @Bindable var model: ScreenshotToolbarModel
    let onUndo: () -> Void
    let onOCR: () -> Void
    let onOCRTranslate: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @State private var hoveredTool: ScreenshotTool?
    @State private var hoveredAction: String?

    var body: some View {
        HStack(spacing: 8) {
            // Annotation Tools Group
            HStack(spacing: 2) {
                ForEach(ScreenshotTool.allCases) { tool in
                    let isSelected = model.activeTool == tool
                    let isHover = hoveredTool == tool
                    Button {
                        model.activeTool = tool
                    } label: {
                        Image(systemName: tool.iconName)
                            .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                            .frame(width: 28, height: 28)
                            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.88))
                            .background {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.accentColor)
                                } else if isHover {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.primary.opacity(0.10))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveredTool = $0 ? tool : (hoveredTool == tool ? nil : hoveredTool) }
                    .help(tool.label)
                }
            }

            toolbarDivider

            // Recessed Color Palette + Undo
            HStack(spacing: 5) {
                HStack(spacing: 5) {
                    ForEach(ScreenshotToolbarModel.palette, id: \.self) { nsColor in
                        let isSelected = model.strokeColor == nsColor
                        Button {
                            model.strokeColor = nsColor
                        } label: {
                            Circle()
                                .fill(Color(nsColor: nsColor))
                                .frame(width: 13, height: 13)
                                .overlay {
                                    Circle()
                                        .strokeBorder(
                                            isSelected ? Color.white : Color.primary.opacity(0.22),
                                            lineWidth: isSelected ? 2 : 0.8
                                        )
                                }
                                .scaleEffect(isSelected ? 1.15 : 1.0)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.07), in: Capsule())

                actionIconButton(id: "undo", icon: "arrow.uturn.backward", help: "撤销 (⌘Z)", disabled: !model.canUndo, action: onUndo)
            }

            toolbarDivider

            // Output Actions
            HStack(spacing: 4) {
                actionIconButton(id: "ocr", icon: "text.viewfinder", help: "文字识别 (O)", disabled: false, action: onOCR)
                actionIconButton(id: "translate", icon: "translate", help: "识别并翻译 (W)", disabled: false, action: onOCRTranslate)
                actionPillButton(id: "pin", icon: "pin", title: "贴图", help: "贴图到屏幕 (T)", action: onPin)
                actionIconButton(id: "save", icon: "arrow.down.to.line", help: "保存 (⌘S)", disabled: false, action: onSave)
                actionIconButton(id: "cancel", icon: "xmark", help: "取消 (Esc)", disabled: false, action: onCancel)

                Button(action: onConfirm) {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                        Text("复制")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("完成并复制 (↵)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.16))
            .frame(width: 1, height: 18)
    }

    private func actionIconButton(id: String, icon: String, help: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        let isHover = hoveredAction == id && !disabled
        return Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .foregroundStyle(disabled ? Color.primary.opacity(0.28) : Color.primary.opacity(0.88))
                .background {
                    if isHover {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.10))
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hoveredAction = $0 ? id : (hoveredAction == id ? nil : hoveredAction) }
        .help(help)
    }

    private func actionPillButton(id: String, icon: String, title: String, help: String, action: @escaping () -> Void) -> some View {
        let isHover = hoveredAction == id
        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Color.primary.opacity(0.9))
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color.primary.opacity(isHover ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hoveredAction = $0 ? id : (hoveredAction == id ? nil : hoveredAction) }
        .help(help)
    }
}
