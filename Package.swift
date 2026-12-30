// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Pluck",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "PasteCore", targets: ["PasteCore"]),
        .executable(name: "Pluck", targets: ["PluckApp"]),
        .executable(name: "pluck-mcp", targets: ["PluckMCP"])
    ],
    targets: [
        .target(
            name: "PasteCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Vision")
            ]
        ),
        .executableTarget(
            name: "PluckApp",
            dependencies: ["PasteCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("Charts"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("Translation")
            ]
        ),
        .executableTarget(
            name: "PluckMCP",
            dependencies: ["PasteCore"],
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        ),
        .testTarget(
            name: "PasteCoreTests",
            dependencies: ["PasteCore"]
        )
    ]
)
