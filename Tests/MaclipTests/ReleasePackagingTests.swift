import Foundation
import Testing

@Suite struct ReleasePackagingTests {
    private func verify(_ contents: String, denylist: String = "restricted-example\n保密样例") throws -> (Int32, String) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = directory.appendingPathComponent("binary-strings")
        try Data(contents.utf8).write(to: fixture)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Scripts/verify-release-strings.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, fixture.path]
        var environment = ProcessInfo.processInfo.environment
        environment["RELEASE_DENYLIST"] = denylist
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func rejectsRelocatedBuildPathFallbacks() throws {
        for path in [
            "/private/tmp/maclip-release-fixture/.build/arm64/release/Maclip_MaclipCore.bundle",
            "/tmp/fixture-build/Build/Products/Release/KeyboardShortcuts_KeyboardShortcuts.bundle",
            "/neutral/DerivedData/Build/Intermediates.noindex/resource_bundle_accessor.swift",
            "/neutral/.build/release/KeyboardShortcuts_KeyboardShortcuts.bundle"
        ] {
            let (status, output) = try verify(path + "\n")
            #expect(status != 0)
            #expect(output.contains("build_paths=1"))
        }
    }

    @Test func rejectsPersonalPathsAndConfiguredPrivateMarkers() throws {
        for marker in ["/" + "Users/fixture/source.swift", "RESTRICTED-EXAMPLE", "保密样例"] {
            #expect(try verify(marker + "\n").0 != 0)
        }
    }

    @Test func reportsCountsWithoutRevealingConfiguredPatterns() throws {
        let (status, output) = try verify("restricted-example\n保密样例\n")
        #expect(status != 0)
        #expect(output.contains("private_markers=2"))
        #expect(!output.contains("restricted-example"))
        #expect(!output.contains("保密样例"))
    }

    @Test func refusesMissingPrivateConfiguration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Scripts/verify-release-strings.sh")
        let copy = root.appendingPathComponent("Scripts/check.sh")
        try FileManager.default.copyItem(at: script, to: copy)
        let binary = root.appendingPathComponent("binary")
        try Data("safe\n".utf8).write(to: binary)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [copy.path, binary.path]
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "RELEASE_DENYLIST")
        process.environment = environment
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus != 0)
    }

    @Test func acceptsRelocatableResourceNamesAndPublicIdentifiers() throws {
        let (status, output) = try verify("""
        Maclip_MaclipCore.bundle
        KeyboardShortcuts_KeyboardShortcuts.bundle
        com.zhiyozhao.maclip
        uzhaoyangqi
        file:///tmp/alpha.docx
        """)
        #expect(status == 0)
        #expect(output.contains("build_paths=0"))
    }
}
