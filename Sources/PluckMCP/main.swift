import Foundation
import PasteCore

@main
struct PluckMCPMain {
    static func main() {
        let paths = StoragePaths()
        let configStore = ConfigStore(paths: paths)
        guard let store = try? SQLiteStore(paths: paths) else {
            fputs("Failed to open SQLiteStore\n", stderr)
            exit(1)
        }

        let handler = MCPServerHandler(store: store, configStore: configStore)

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let response = handler.handleLine(trimmed) {
                print(response)
                fflush(stdout)
            }
        }
    }
}
