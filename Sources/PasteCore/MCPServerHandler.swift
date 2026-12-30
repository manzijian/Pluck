import Foundation
import AppKit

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
            let limit = min(50, max(1, (arguments["limit"] as? Int) ?? 10))
            let pinnedOnly = (arguments["pinned_only"] as? Bool) ?? false
            let typeStr = (arguments["type"] as? String) ?? "all"
            let filter: ClipboardFilter = pinnedOnly ? .pinned : (ClipboardFilter(rawValue: typeStr) ?? .all)

            do {
                var items = try store.fetchSummaries(filter: filter, query: "", limit: limit, offset: 0)
                if !config.mcpAllowImages {
                    items = items.filter { $0.type != .image }
                }
                return jsonToolResponse(items.map { serializeItem($0, allowImages: config.mcpAllowImages) })
            } catch {
                return textToolResponse("Query failed: \(error)", isError: true)
            }

        case "search_clipboard":
            let query = (arguments["query"] as? String) ?? ""
            let limit = min(50, max(1, (arguments["limit"] as? Int) ?? 15))
            let typeStr = (arguments["type"] as? String) ?? "all"
            let filter = ClipboardFilter(rawValue: typeStr) ?? .all

            do {
                var items = try store.fetchSummaries(filter: filter, query: query, limit: limit, offset: 0)
                if !config.mcpAllowImages {
                    items = items.filter { $0.type != .image }
                }
                return jsonToolResponse(items.map { serializeItem($0, allowImages: config.mcpAllowImages) })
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

    private func serializeItem(_ item: ClipboardItemSummary, allowImages: Bool) -> [String: Any] {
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
