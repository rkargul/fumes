import XCTest
@testable import FumesCore

/// Pins the two properties that make the cache safe to construct: it touches no
/// file until asked, and naming its location creates nothing on disk.
final class UsageCacheTests: XCTestCase {

    private func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `init` used to read and decode the backing file, and because it is a
    /// default argument on `UsageManager.init` that ran on the main actor during
    /// launch.
    func testInitDoesNotReadTheFile() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURL = directory.appendingPathComponent("cache.json")
        let stored = ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(id: "session", name: "Session", percentage: 42, unit: .percentage)],
            fetchedAt: Date()
        )
        try JSONEncoder().encode(["claude": stored]).write(to: fileURL)

        let cache = UsageCache(fileURL: fileURL)
        let beforeLoad = await cache.usage(for: .claude)
        XCTAssertNil(beforeLoad, "Nothing should be read until load() is called")

        await cache.load()
        let afterLoad = await cache.usage(for: .claude)
        XCTAssertEqual(afterLoad?.limits.first?.percentage, 42)
    }

    func testLoadIsIdempotentAndDoesNotUndoAStore() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = UsageCache(fileURL: directory.appendingPathComponent("cache.json"))
        await cache.store(Fixtures.usage(percentages: [("session", 10)]))

        await cache.load()
        await cache.load()

        let usage = await cache.usage(for: .claude)
        XCTAssertEqual(usage?.limits.first?.percentage, 10)
    }

    /// Naming the default location used to create `Application Support/Fumes`,
    /// which made `LegacyMigration` think a previous install had already been
    /// migrated and skip silently.
    func testNamingTheDefaultLocationCreatesNothing() {
        let directory = UsageCache.directoryURL()
        let existedBefore = FileManager.default.fileExists(atPath: directory.path)

        _ = UsageCache.defaultFileURL()

        XCTAssertEqual(
            FileManager.default.fileExists(atPath: directory.path),
            existedBefore,
            "Resolving the default file URL must have no side effect on disk"
        )
    }
}
