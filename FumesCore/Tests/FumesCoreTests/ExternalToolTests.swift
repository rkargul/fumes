import XCTest
@testable import FumesCore

final class ExternalToolTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private let suite = "ExternalToolTests"

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tool \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func tool(_ name: String, _ script: String = "#!/bin/sh\n", mode: Int = 0o755) throws -> String {
        let url = folder.appendingPathComponent(name)
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url.path
    }

    func testAChosenLocationReplacesTheSearch() throws {
        let path = try tool("codex")
        XCTAssertTrue(ExternalTool.codex.choose(path, in: defaults))
        XCTAssertEqual(ExternalTool.codex.locate(in: defaults), path)
        XCTAssertNil(ExternalTool.gh.chosenPath(in: defaults), "each tool has its own")

        // Gone: say so rather than quietly run some other copy.
        try FileManager.default.removeItem(atPath: path)
        XCTAssertNil(ExternalTool.codex.locate(in: defaults))

        XCTAssertTrue(ExternalTool.codex.choose(nil, in: defaults))
        XCTAssertNil(ExternalTool.codex.chosenPath(in: defaults))
    }

    func testAFileThatCannotBeTrustedIsRefusedAndChangesNothing() throws {
        let good = try tool("codex")
        XCTAssertTrue(ExternalTool.codex.choose(good, in: defaults))
        for bad in [try tool("plain", mode: 0o644), try tool("shared", mode: 0o777), folder.path, "/nowhere/codex"] {
            XCTAssertFalse(ExternalTool.codex.choose(bad, in: defaults), bad)
        }
        XCTAssertEqual(ExternalTool.codex.chosenPath(in: defaults), good)
    }

    /// An npm install under a version manager: a link to a script that starts
    /// with `env node`, where only that folder has a `node`.
    func testANodeScriptFindsTheNodeBesideIt() async throws {
        _ = try tool("fumes-test-node", "#!/bin/sh\necho ran\n")
        let elsewhere = folder.appendingPathComponent("lib", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let script = elsewhere.appendingPathComponent("codex.js")
        try Data("#!/usr/bin/env fumes-test-node\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let link = folder.appendingPathComponent("codex")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)

        XCTAssertTrue(ExternalTool.codex.choose(link.path, in: defaults))
        let path = try XCTUnwrap(ExternalTool.codex.locate(in: defaults))
        let output = await Subprocess.run(
            executablePath: path, arguments: [],
            environment: ["PATH": ExternalTool.searchPath(for: path, inherited: "/usr/bin:/bin")]
        )
        XCTAssertEqual(output, "ran")
    }
}
