import Foundation
import AppKit

public enum SensitiveContentFilter {
    private static let patterns: [NSRegularExpression] = {
        let raw = [
            // API tokens & provider secrets
            #"\bsk-[A-Za-z0-9_-]{20,}\b"#,
            #"\bgh[pousr]_[A-Za-z0-9_]{20,}\b"#,
            #"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#,
            #"\bAIza[0-9A-Za-z_-]{30,}\b"#,
            #"\bAKIA[0-9A-Z]{16}\b"#,
            #"\bxox[baprs]-[0-9A-Za-z-]{10,}\b"#,
            #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
            #"(?i)\bbearer\s+[A-Za-z0-9._-]{16,}"#,
            #"-----BEGIN (?:RSA |EC |OPENSSH |PGP |DSA )?PRIVATE KEY-----"#,
            // Explicit password / secret / key assignments
            #"(?i)\b(?:password|passwd|pwd|secret|api[_-]?key|access[_-]?key)\b\s*[:=]\s*\S{4,}"#
        ]
        return raw.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private static let cardCandidateRegex = try? NSRegularExpression(pattern: #"(?<!\d)(?:\d[ -]?){13,19}(?!\d)"#)

    public static func containsSensitiveData(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)

        for regex in patterns {
            if regex.firstMatch(in: text, range: range) != nil {
                return true
            }
        }

        if let cardRegex = cardCandidateRegex {
            let matches = cardRegex.matches(in: text, range: range)
            for match in matches {
                let raw = ns.substring(with: match.range)
                let digits = raw.filter(\.isNumber)
                if (13...19).contains(digits.count), passesLuhnCheck(digits) {
                    return true
                }
            }
        }
        return false
    }

    private static func passesLuhnCheck(_ digits: String) -> Bool {
        let chars = Array(digits)
        guard Set(chars).count > 1 else { return false }
        var sum = 0
        for (idx, ch) in chars.reversed().enumerated() {
            guard let val = ch.wholeNumberValue else { return false }
            if idx % 2 == 1 {
                let doubled = val * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += val
            }
        }
        return sum % 10 == 0
    }
}

public final class MCPServerHandler: @unchecked Sendable {
    private let store: SQLiteStore
    private let configStore: ConfigStore
    private let clipboardWriter: (String) -> Void

    public init(
        store: SQLiteStore,
        configStore: ConfigStore,
        clipboardWriter: @escaping (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    ) {
        self.store = store
        self.configStore = configStore
        self.clipboardWriter = clipboardWriter
    }

    public func handleLine(_ line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = req["method"] as? String else {
            return encodeError(id: NSNull(), code: -32700, message: "Parse error")
        }

        let id = req["id"]
        let params = (req["params"] as? [String: Any]) ?? [:]

        // Notifications have no id and expect no reply
        if id == nil {
            return nil
        }
        let reqID = id!

        switch method {
        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": "2024-11-05",
                "capabilities": [
                    "tools": [:]
                ],
                "serverInfo": [
                    "name": "pluck",
                    "version": "1.0.0"
                ]
            ]
            return encodeResult(id: reqID, result: result)

        case "ping":
            return encodeResult(id: reqID, result: [:])

        case "tools/list":
            return encodeResult(id: reqID, result: ["tools": toolDefinitions()])

        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = (params["arguments"] as? [String: Any]) ?? [:]
            let toolResult = callTool(name: name, arguments: args)
            return encodeResult(id: reqID, result: toolResult)

        default:
            return encodeError(id: reqID, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "get_recent_clipboard",
                "description": "Fetch recent clipboard history items from Pluck.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "description": "Max items to return (1-50, default 10)"],
                        "type": ["type": "string", "description": "Optional filter: all, pinned, text, code, link, image"],
                        "pinned_only": ["type": "boolean", "description": "Return only pinned items"]
                    ]
                ]
            ],
            [
                "name": "search_clipboard",
                "description": "Full-text search across clipboard history items.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Search keyword"],
                        "type": ["type": "string", "description": "Optional filter: all, pinned, text, code, link, image"],
                        "limit": ["type": "integer", "description": "Max items to return (1-50, default 15)"]
                    ],
                    "required": ["query"]
                ]
            ],
            [
                "name": "get_clipboard_stats",
                "description": "Get daily and 24-hour clipboard usage statistics.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "days": ["type": "integer", "description": "Number of days to aggregate (default 7, max 30)"]
                    ]
                ]
            ],
            [
                "name": "copy_to_clipboard",
                "description": "Write text to the macOS system clipboard.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "text": ["type": "string", "description": "Text content to place on the clipboard"]
                    ],
                    "required": ["text"]
                ]
            ]
        ]
    }

    private func callTool(name: String, arguments: [String: Any]) -> [String: Any] {
        let config = configStore.load()
        guard config.mcpEnabled else {
            return textToolResponse("MCP service is disabled in Pluck settings.", isError: true)
        }

        switch name {
        case "get_recent_clipboard":
            guard config.mcpReadScope != .searchOnly else {
                return textToolResponse("Direct recent listing is disabled under 'searchOnly' MCP scope in Pluck settings.", isError: true)
            }
            let maxAllowed = config.mcpReadScope == .recent10 ? 10 : 50
            let limit = min(maxAllowed, max(1, (arguments["limit"] as? Int) ?? 10))
            let pinnedOnly = (arguments["pinned_only"] as? Bool) ?? false
            let typeStr = (arguments["type"] as? String) ?? "all"
            let filter: ClipboardFilter = pinnedOnly ? .pinned : (ClipboardFilter(rawValue: typeStr) ?? .all)

            do {
                var items = try store.fetchSummaries(filter: filter, query: "", limit: limit, offset: 0)
                if !config.mcpAllowImages {
                    items = items.filter { $0.type != .image }
                }
                let payloads = items.compactMap { serializeItemIfAllowed($0, allowImages: config.mcpAllowImages, redactSensitive: config.mcpRedactSensitive) }
                return jsonToolResponse(payloads)
            } catch {
                return textToolResponse("Query failed: \(error)", isError: true)
            }

        case "search_clipboard":
            let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                return textToolResponse("Missing required 'query' argument.", isError: true)
            }
            let requestedLimit = min(50, max(1, (arguments["limit"] as? Int) ?? 15))
            let typeStr = (arguments["type"] as? String) ?? "all"
            let filter = ClipboardFilter(rawValue: typeStr) ?? .all

            do {
                var items: [ClipboardItemSummary]
                if config.mcpReadScope == .recent10 {
                    let top10 = try store.fetchSummaries(filter: filter, query: "", limit: 10, offset: 0)
                    items = top10.filter { item in
                        item.title.localizedCaseInsensitiveContains(query)
                            || item.previewText.localizedCaseInsensitiveContains(query)
                            || item.sourceAppName.localizedCaseInsensitiveContains(query)
                            || (item.urlString?.localizedCaseInsensitiveContains(query) ?? false)
                    }
                    items = Array(items.prefix(min(10, requestedLimit)))
                } else {
                    items = try store.fetchSummaries(filter: filter, query: query, limit: requestedLimit, offset: 0)
                }
                if !config.mcpAllowImages {
                    items = items.filter { $0.type != .image }
                }
                let payloads = items.compactMap { serializeItemIfAllowed($0, allowImages: config.mcpAllowImages, redactSensitive: config.mcpRedactSensitive) }
                return jsonToolResponse(payloads)
            } catch {
                return textToolResponse("Search failed: \(error)", isError: true)
            }

        case "get_clipboard_stats":
            let days = min(30, max(1, (arguments["days"] as? Int) ?? 7))
            do {
                let analytics = try store.fetchAnalytics(days: days)
                let data = try JSONEncoder().encode(analytics)
                let jsonStr = String(data: data, encoding: .utf8) ?? "{}"
                return textToolResponse(jsonStr, isError: false)
            } catch {
                return textToolResponse("Stats failed: \(error)", isError: true)
            }

        case "copy_to_clipboard":
            guard config.mcpAllowWrite else {
                return textToolResponse("Clipboard write via MCP is disabled in Pluck settings.", isError: true)
            }
            guard let text = arguments["text"] as? String, !text.isEmpty else {
                return textToolResponse("Missing required 'text' argument.", isError: true)
            }
            clipboardWriter(text)
            return textToolResponse("Copied \(text.count) characters to clipboard.", isError: false)

        default:
            return textToolResponse("Unknown tool: \(name)", isError: true)
        }
    }

    private func serializeItemIfAllowed(_ item: ClipboardItemSummary, allowImages: Bool, redactSensitive: Bool) -> [String: Any]? {
        var dict: [String: Any] = [
            "id": item.id,
            "type": item.type.rawValue,
            "title": item.title,
            "source_app": item.sourceAppName,
            "is_pinned": item.isPinned,
            "last_copied_at": ISO8601DateFormatter().string(from: item.lastCopiedAt),
            "copy_count": item.copyCount
        ]
        if item.type == .image {
            if allowImages {
                dict["width"] = item.imageWidth
                dict["height"] = item.imageHeight
                if let path = item.originalPath { dict["image_path"] = path }
            }
        } else {
            let full = (try? store.fetchFullText(id: item.id)) ?? item.previewText
            if redactSensitive && (
                SensitiveContentFilter.containsSensitiveData(full)
                || SensitiveContentFilter.containsSensitiveData(item.title)
                || (item.urlString.map(SensitiveContentFilter.containsSensitiveData) ?? false)
            ) {
                return nil
            }
            dict["content"] = full
            if let url = item.urlString { dict["url"] = url }
        }
        return dict
    }

    private func jsonToolResponse(_ object: Any) -> [String: Any] {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])) ?? Data("[]".utf8)
        let str = String(data: data, encoding: .utf8) ?? "[]"
        return textToolResponse(str, isError: false)
    }

    private func textToolResponse(_ text: String, isError: Bool) -> [String: Any] {
        [
            "content": [
                ["type": "text", "text": text]
            ],
            "isError": isError
        ]
    }

    private func encodeResult(id: Any, result: Any) -> String? {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func encodeError(id: Any, code: Int, message: String) -> String? {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
