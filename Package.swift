// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Maclip",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    // The native macOS application target consumes the same core package
    // as SwiftPM tests; Xcode owns app/resource-bundle assembly.
    products: [.library(name: "MaclipCore", targets: ["MaclipCore"])],
    dependencies: [
        // Official Swift binding release: checksum-verified XCFramework.
        .package(url: "https://github.com/zhiyozhao/fzf-pinyin", exact: "0.2.1"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.0.0")
    ],
    targets: [
        // Search & model layer: query parsing, fzfp matching, the
        // matching pipeline and the ClipboardItem model. Pure logic — no
        // AppKit, no pasteboard, no persistence — so regression tests need
        // no system permissions. Cross-target API uses `package` visibility.
        .target(
            name: "MaclipCore",
            dependencies: [.product(name: "Fzfp", package: "fzf-pinyin")],
            path: "Sources/MaclipCore",
            resources: [.process("Resources")]
        ),
        // App shell: lifecycle, menu bar, NSPanel UI, clipboard monitoring,
        // SQLite persistence, Accessibility, paste simulation.
        .executableTarget(
            name: "Maclip",
            dependencies: [
                "MaclipCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
            ],
            path: "Sources/Maclip"
        ),
        .testTarget(
            name: "MaclipCoreTests",
            dependencies: ["MaclipCore"],
            path: "Tests/MaclipCoreTests"
        ),
        // Integration tests for capture, storage, write-back and migration.
        // Uses named pasteboards (NSPasteboard(name:)) and temp directories —
        // never the system pasteboard or the user's real database.
        .testTarget(
            name: "MaclipTests",
            dependencies: ["Maclip", "MaclipCore"],
            path: "Tests/MaclipTests"
        ),
    ]
)
