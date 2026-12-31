import Foundation
import Carbon.HIToolbox

public enum ClipboardItemType: String, Codable, CaseIterable, Sendable {
    case text
    case code
    case link
    case image
    case file
    case color

    public var displayName: String {
        switch self {
        case .text: return "文本"
        case .code: return "代码"
        case .link: return "网址"
        case .image: return "图片"
        case .file: return "文件"
        case .color: return "颜色"
        }
    }
}

public enum ClipboardFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case pinned
    case image
    case text
    case link
    case code

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .pinned: return "置顶"
        case .image: return "图片"
        case .text: return "文本"
        case .link: return "网址"
        case .code: return "代码"
        }
    }
}

public struct ClipboardItemSummary: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public let type: ClipboardItemType
    public let title: String
    public let previewText: String
    public let sourceAppName: String
    public let sourceAppBundleID: String
    public let urlString: String?
    public let hexColor: String?
    public let imageWidth: Int
    public let imageHeight: Int
    public let byteSize: Int64
    public let thumbnailPath: String?
    public let originalPath: String?
    public let fullTextPath: String?
    public let isPinned: Bool
    public let createdAt: Date
    public let lastCopiedAt: Date
    public let copyCount: Int

    public init(
        id: Int64,
        type: ClipboardItemType,
        title: String,
        previewText: String,
        sourceAppName: String,
        sourceAppBundleID: String,
        urlString: String?,
        hexColor: String?,
        imageWidth: Int,
        imageHeight: Int,
        byteSize: Int64,
        thumbnailPath: String?,
        originalPath: String?,
        fullTextPath: String?,
        isPinned: Bool,
        createdAt: Date,
        lastCopiedAt: Date,
        copyCount: Int
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.previewText = previewText
        self.sourceAppName = sourceAppName
        self.sourceAppBundleID = sourceAppBundleID
        self.urlString = urlString
        self.hexColor = hexColor
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.byteSize = byteSize
        self.thumbnailPath = thumbnailPath
        self.originalPath = originalPath
        self.fullTextPath = fullTextPath
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.lastCopiedAt = lastCopiedAt
        self.copyCount = copyCount
    }
}

public enum PopupPositionMode: String, Codable, CaseIterable, Sendable {
    case screenCenter
    case nearMouse
    case rememberLast

    public var title: String {
        switch self {
        case .screenCenter: return "鼠标所在屏幕中央"
        case .nearMouse: return "跟随鼠标位置"
        case .rememberLast: return "记住上次位置"
        }
    }
}

public enum MenuBarClickMode: String, Codable, CaseIterable, Sendable {
    case menu
    case togglePanel

    public var title: String {
        switch self {
        case .menu: return "左键弹出浮窗"
        case .togglePanel: return "左键开关主面板，右键弹浮窗"
        }
    }
}

public enum RetentionDaysOption: Int, Codable, CaseIterable, Sendable {
    case sevenDays = 7
    case thirtyDays = 30
    case ninetyDays = 90
    case oneYear = 365
    case forever = 0

    public var title: String {
        switch self {
        case .sevenDays: return "7 天"
        case .thirtyDays: return "30 天"
        case .ninetyDays: return "90 天"
        case .oneYear: return "1 年"
        case .forever: return "永久"
        }
    }
}

public enum RetentionMaxCountOption: Int, Codable, CaseIterable, Sendable {
    case count500 = 500
    case count1000 = 1000
    case count2000 = 2000
    case unlimited = 0

    public var title: String {
        switch self {
        case .count500: return "500 条"
        case .count1000: return "1000 条"
        case .count2000: return "2000 条"
        case .unlimited: return "不限"
        }
    }
}

public enum MCPReadScope: String, Codable, CaseIterable, Sendable {
    case recent10
    case all
    case searchOnly

    public var title: String {
        switch self {
        case .recent10: return "仅最近 10 条"
        case .all: return "全部历史"
        case .searchOnly: return "仅允许搜索"
        }
    }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var shortcutKeyCode: UInt32
    public var shortcutModifiers: UInt32
    public var screenshotKeyCode: UInt32
    public var screenshotModifiers: UInt32
    public var popupPosition: PopupPositionMode
    public var autoCloseAfterCopy: Bool
    public var autoPasteAfterSelect: Bool
    public var launchAtLogin: Bool
    public var showInDock: Bool
    public var menuBarClickMode: MenuBarClickMode
    public var retentionDays: RetentionDaysOption
    public var maxCount: RetentionMaxCountOption
    public var ignorePasswordManagers: Bool
    public var blacklistBundleIDs: [String]
    public var mcpEnabled: Bool
    public var mcpReadScope: MCPReadScope
    public var mcpRedactSensitive: Bool
    public var mcpAllowWrite: Bool
    public var mcpAllowImages: Bool
    public var lastWindowX: Double?
    public var lastWindowY: Double?

    public init(
        shortcutKeyCode: UInt32,
        shortcutModifiers: UInt32,
        screenshotKeyCode: UInt32,
        screenshotModifiers: UInt32,
        popupPosition: PopupPositionMode,
        autoCloseAfterCopy: Bool,
        autoPasteAfterSelect: Bool = false,
        launchAtLogin: Bool,
        showInDock: Bool,
        menuBarClickMode: MenuBarClickMode,
        retentionDays: RetentionDaysOption,
        maxCount: RetentionMaxCountOption,
        ignorePasswordManagers: Bool,
        blacklistBundleIDs: [String],
        mcpEnabled: Bool,
        mcpReadScope: MCPReadScope = .recent10,
        mcpRedactSensitive: Bool = true,
        mcpAllowWrite: Bool,
        mcpAllowImages: Bool,
        lastWindowX: Double?,
        lastWindowY: Double?
    ) {
        self.shortcutKeyCode = shortcutKeyCode
        self.shortcutModifiers = shortcutModifiers
        self.screenshotKeyCode = screenshotKeyCode
        self.screenshotModifiers = screenshotModifiers
        self.popupPosition = popupPosition
        self.autoCloseAfterCopy = autoCloseAfterCopy
        self.autoPasteAfterSelect = autoPasteAfterSelect
        self.launchAtLogin = launchAtLogin
        self.showInDock = showInDock
        self.menuBarClickMode = menuBarClickMode
        self.retentionDays = retentionDays
        self.maxCount = maxCount
        self.ignorePasswordManagers = ignorePasswordManagers
        self.blacklistBundleIDs = blacklistBundleIDs
        self.mcpEnabled = mcpEnabled
        self.mcpReadScope = mcpReadScope
        self.mcpRedactSensitive = mcpRedactSensitive
        self.mcpAllowWrite = mcpAllowWrite
        self.mcpAllowImages = mcpAllowImages
        self.lastWindowX = lastWindowX
        self.lastWindowY = lastWindowY
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = AppConfig.default
        shortcutKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .shortcutKeyCode) ?? def.shortcutKeyCode
        shortcutModifiers = try c.decodeIfPresent(UInt32.self, forKey: .shortcutModifiers) ?? def.shortcutModifiers
        screenshotKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .screenshotKeyCode) ?? def.screenshotKeyCode
        screenshotModifiers = try c.decodeIfPresent(UInt32.self, forKey: .screenshotModifiers) ?? def.screenshotModifiers
        popupPosition = try c.decodeIfPresent(PopupPositionMode.self, forKey: .popupPosition) ?? def.popupPosition
        autoCloseAfterCopy = try c.decodeIfPresent(Bool.self, forKey: .autoCloseAfterCopy) ?? def.autoCloseAfterCopy
        autoPasteAfterSelect = try c.decodeIfPresent(Bool.self, forKey: .autoPasteAfterSelect) ?? def.autoPasteAfterSelect
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? def.launchAtLogin
        showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? def.showInDock
        menuBarClickMode = try c.decodeIfPresent(MenuBarClickMode.self, forKey: .menuBarClickMode) ?? def.menuBarClickMode
        retentionDays = try c.decodeIfPresent(RetentionDaysOption.self, forKey: .retentionDays) ?? def.retentionDays
        maxCount = try c.decodeIfPresent(RetentionMaxCountOption.self, forKey: .maxCount) ?? def.maxCount
        ignorePasswordManagers = try c.decodeIfPresent(Bool.self, forKey: .ignorePasswordManagers) ?? def.ignorePasswordManagers
        blacklistBundleIDs = try c.decodeIfPresent([String].self, forKey: .blacklistBundleIDs) ?? def.blacklistBundleIDs
        mcpEnabled = try c.decodeIfPresent(Bool.self, forKey: .mcpEnabled) ?? def.mcpEnabled
        mcpReadScope = try c.decodeIfPresent(MCPReadScope.self, forKey: .mcpReadScope) ?? def.mcpReadScope
        mcpRedactSensitive = try c.decodeIfPresent(Bool.self, forKey: .mcpRedactSensitive) ?? def.mcpRedactSensitive
        mcpAllowWrite = try c.decodeIfPresent(Bool.self, forKey: .mcpAllowWrite) ?? def.mcpAllowWrite
        mcpAllowImages = try c.decodeIfPresent(Bool.self, forKey: .mcpAllowImages) ?? def.mcpAllowImages
        lastWindowX = try c.decodeIfPresent(Double.self, forKey: .lastWindowX)
        lastWindowY = try c.decodeIfPresent(Double.self, forKey: .lastWindowY)
    }

    public static var `default`: AppConfig {
        AppConfig(
            shortcutKeyCode: UInt32(kVK_ANSI_2),
            shortcutModifiers: UInt32(cmdKey),
            screenshotKeyCode: UInt32(kVK_ANSI_1),
            screenshotModifiers: UInt32(cmdKey),
            popupPosition: .screenCenter,
            autoCloseAfterCopy: true,
            autoPasteAfterSelect: false,
            launchAtLogin: false,
            showInDock: false,
            menuBarClickMode: .menu,
            retentionDays: .thirtyDays,
            maxCount: .count1000,
            ignorePasswordManagers: true,
            blacklistBundleIDs: [
                "com.1password.1password",
                "com.agilebits.onepassword7",
                "com.bitwarden.desktop",
                "com.apple.keychainaccess"
            ],
            mcpEnabled: false,
            mcpReadScope: .recent10,
            mcpRedactSensitive: true,
            mcpAllowWrite: false,
            mcpAllowImages: true,
            lastWindowX: nil,
            lastWindowY: nil
        )
    }

    public var shortcutDisplayString: String {
        Self.formatShortcut(keyCode: shortcutKeyCode, modifiers: shortcutModifiers)
    }

    public var screenshotShortcutDisplayString: String {
        Self.formatShortcut(keyCode: screenshotKeyCode, modifiers: screenshotModifiers)
    }

    public static func formatShortcut(keyCode: UInt32, modifiers: UInt32) -> String {
        var result = ""
        if (modifiers & UInt32(controlKey)) != 0 { result += "⌃" }
        if (modifiers & UInt32(optionKey)) != 0 { result += "⌥" }
        if (modifiers & UInt32(shiftKey)) != 0 { result += "⇧" }
        if (modifiers & UInt32(cmdKey)) != 0 { result += "⌘" }
        result += KeyCodeMapper.displayName(for: keyCode)
        return result
    }
}

public struct DailyCopyStat: Identifiable, Codable, Sendable {
    public var id: String { date }
    public let date: String
    public let shortLabel: String
    public let total: Int
    public let textCount: Int
    public let codeCount: Int
    public let linkCount: Int
    public let imageCount: Int
}

public struct HourlyCopyStat: Identifiable, Codable, Sendable {
    public var id: Int { hour }
    public let hour: Int
    public let count: Int
}

public struct AppCopyStat: Identifiable, Codable, Sendable {
    public var id: String { appName }
    public let appName: String
    public let count: Int
}

public struct ClipboardAnalytics: Codable, Sendable {
    public let todayCount: Int
    public let totalInRange: Int
    public let peakHour: Int
    public let peakHourCount: Int
    public let dailyStats: [DailyCopyStat]
    public let hourlyStats: [HourlyCopyStat]
    public let topApps: [AppCopyStat]

    public static let empty = ClipboardAnalytics(
        todayCount: 0,
        totalInRange: 0,
        peakHour: 0,
        peakHourCount: 0,
        dailyStats: [],
        hourlyStats: (0..<24).map { HourlyCopyStat(hour: $0, count: 0) },
        topApps: []
    )
}

public enum KeyCodeMapper {
    public static func displayName(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2",
            UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5",
            UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
            UInt32(kVK_ANSI_9): "9",
            UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
            UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
            UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
            UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
            UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
            UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
            UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
            UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
            UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
            UInt32(kVK_Space): "Space",
            UInt32(kVK_Return): "↩",
            UInt32(kVK_Tab): "⇥",
            UInt32(kVK_ANSI_Grave): "`"
        ]
        return map[keyCode] ?? "#\(keyCode)"
    }
}
