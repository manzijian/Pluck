import Foundation
import CryptoKit

public enum ClipboardClassifier {
    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func classifyText(_ rawText: String, sourceBundleID: String) -> (
        type: ClipboardItemType,
        title: String,
        preview: String,
        urlString: String?,
        hexColor: String?
    ) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Hex color detection (#RGB, #RRGGBB, #RRGGBBAA)
        if isHexColor(trimmed) {
            return (.color, trimmed.uppercased(), trimmed.uppercased(), nil, normalizeHexColor(trimmed))
        }

        // 2. Single-line HTTP(S) URL detection
        if !trimmed.contains("\n"),
           let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           url.host != nil {
            let host = url.host ?? trimmed
            return (.link, host, trimmed, trimmed, nil)
        }

        // 3. Code heuristic
        if looksLikeCode(trimmed, bundleID: sourceBundleID) {
            let firstLine = firstNonEmptyLine(trimmed)
            return (.code, firstLine, String(trimmed.prefix(400)), nil, nil)
        }

        let firstLine = firstNonEmptyLine(trimmed)
        return (.text, firstLine, String(trimmed.prefix(400)), nil, nil)
    }

    private static func firstNonEmptyLine(_ text: String) -> String {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty {
                return String(s.prefix(120))
            }
        }
        return String(text.prefix(120))
    }

    private static func isHexColor(_ s: String) -> Bool {
        guard s.hasPrefix("#") else { return false }
        let hex = s.dropFirst()
        guard hex.count == 6 || hex.count == 3 || hex.count == 8 else { return false }
        return hex.allSatisfy { $0.isHexDigit }
    }

    private static func normalizeHexColor(_ s: String) -> String {
        let hex = String(s.dropFirst()).uppercased()
        if hex.count == 3 {
            let chars = Array(hex)
            return "#\(chars[0])\(chars[0])\(chars[1])\(chars[1])\(chars[2])\(chars[2])"
        }
        return "#" + String(hex.prefix(6))
    }

    private static func looksLikeCode(_ text: String, bundleID: String) -> Bool {
        let codeBundles: Set<String> = [
            "com.apple.dt.Xcode",
            "com.microsoft.VSCode",
            "com.todesktop.230313mzl4w4u92", // Cursor
            "com.apple.Terminal",
            "com.googlecode.iterm2",
            "dev.warp.Warp-Stable",
            "com.mitchellh.ghostty"
        ]
        if codeBundles.contains(bundleID) && text.count >= 12 {
            return true
        }
        let codeTokens = [
            "func ", "struct ", "class ", "import ", "const ", "let ", "var ",
            "def ", "return ", "=>", "->", "{", "}", "SELECT ", "CREATE TABLE",
            "#!/", "swift ", "git ", "docker ", "npm ", "curl "
        ]
        var hits = 0
        for token in codeTokens where text.contains(token) {
            hits += 1
            if hits >= 2 { return true }
        }
        return text.contains("\n") && (text.contains("{\n") || text.contains(";\n"))
    }
}

public enum RelativeTimeFormatter {
    private static let sameDayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    private static let sameYearFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM/dd HH:mm"
        return df
    }()

    private static let fullDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy/MM/dd HH:mm"
        return df
    }()

    public static func string(for date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 45 { return "刚刚" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)分钟前" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)小时前" }
        let days = hours / 24
        if days < 30 { return "\(days)天前" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd"
        return formatter.string(from: date)
    }

    public static func exactTimeString(for date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) {
            return sameDayFormatter.string(from: date)
        }
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return sameYearFormatter.string(from: date)
        }
        return fullDateFormatter.string(from: date)
    }
}
