import XCTest
@testable import FumesCore

/// The rename from AI Usage Bar to Fumes changed the bundle identifier, and
/// with it the UserDefaults domain and the Application Support directory. These
/// pin the migration that keeps an existing install's settings and history.
final class LegacyMigrationTests: XCTestCase {

    private func makeDefaults() -> (UserDefaults, () -> Void) {
        let name = "LegacyMigrationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (defaults, { defaults.removePersistentDomain(forName: name) })
    }

    private func makeLegacyDefaults() -> (UserDefaults, () -> Void) {
        let defaults = UserDefaults(suiteName: LegacyMigration.legacyDefaultsDomain)!
        return (defaults, {
            defaults.removeObject(forKey: "preferences")
            defaults.removeObject(forKey: "notificationThresholdState")
        })
    }

    // MARK: - Preferences

    func testPreferencesAndNotificationStateCarryOver() throws {
        let (current, cleanCurrent) = makeDefaults()
        let (legacy, cleanLegacy) = makeLegacyDefaults()
        defer { cleanCurrent(); cleanLegacy() }

        var old = Preferences.default
        old.enabledProviders = [.claude, .githubCopilot]
        old.hasCompletedFirstRun = true
        legacy.set(try JSONEncoder().encode(old), forKey: "preferences")
        legacy.set(["claude|session|123": 75.0], forKey: "notificationThresholdState")

        XCTAssertTrue(LegacyMigration.run(defaults: current))

        let carried = PreferencesStore(defaults: current).load()
        XCTAssertEqual(carried.enabledProviders, [.claude, .githubCopilot],
                       "Providers must stay connected across the rename")
        XCTAssertTrue(carried.hasCompletedFirstRun,
                      "Onboarding must not run again")

        XCTAssertEqual(
            NotificationStateStore(defaults: current).load()["claude|session|123"], 75.0,
            "Already-delivered notifications must not replay"
        )
    }

    /// Runs on every launch, so it has to be harmless once it has done its job.
    func testExistingDataIsNeverOverwritten() throws {
        let (current, cleanCurrent) = makeDefaults()
        let (legacy, cleanLegacy) = makeLegacyDefaults()
        defer { cleanCurrent(); cleanLegacy() }

        var new = Preferences.default
        new.enabledProviders = [.githubCopilot]
        current.set(try JSONEncoder().encode(new), forKey: "preferences")

        var old = Preferences.default
        old.enabledProviders = [.claude]
        legacy.set(try JSONEncoder().encode(old), forKey: "preferences")

        LegacyMigration.run(defaults: current)

        XCTAssertEqual(
            PreferencesStore(defaults: current).load().enabledProviders, [.githubCopilot],
            "Current data wins; the migration must not clobber it"
        )
    }

    func testRunningTwiceChangesNothingTheSecondTime() throws {
        let (current, cleanCurrent) = makeDefaults()
        let (legacy, cleanLegacy) = makeLegacyDefaults()
        defer { cleanCurrent(); cleanLegacy() }

        legacy.set(try JSONEncoder().encode(Preferences.default), forKey: "preferences")

        XCTAssertTrue(LegacyMigration.run(defaults: current))
        XCTAssertFalse(LegacyMigration.run(defaults: current), "Idempotent")
    }

    func testNothingToMigrateIsNotAnError() {
        let (current, cleanCurrent) = makeDefaults()
        let (_, cleanLegacy) = makeLegacyDefaults()
        defer { cleanCurrent(); cleanLegacy() }

        XCTAssertFalse(LegacyMigration.run(defaults: current))
        XCTAssertEqual(PreferencesStore(defaults: current).load(), .default)
    }

    // MARK: - Application Support

    /// The old directory is copied, not moved, so a failure part way through
    /// cannot destroy the only copy of the data.
    func testSupportDirectoryIsCopiedNotMoved() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileManager = ScopedFileManager(root: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent(LegacyMigration.legacySupportDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: source.appendingPathComponent("usage-cache.json"))

        let (current, cleanCurrent) = makeDefaults()
        defer { cleanCurrent() }

        XCTAssertTrue(LegacyMigration.run(defaults: current, fileManager: fileManager))

        let destination = root.appendingPathComponent(SupportDirectory.name, isDirectory: true)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: destination.appendingPathComponent("usage-cache.json").path),
            "The cache must survive the rename"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: source.path),
            "The original is left in place as a fallback"
        )

        XCTAssertFalse(
            LegacyMigration.run(defaults: current, fileManager: fileManager),
            "Second run is a no-op now that every file has arrived"
        )
    }

    /// Migration used to bail whenever the destination directory existed, so
    /// anything that created it first, such as naming a path inside it, silently
    /// discarded the previous install's data.
    func testMigratesIntoADestinationDirectoryThatAlreadyExists() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileManager = ScopedFileManager(root: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent(LegacyMigration.legacySupportDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: source.appendingPathComponent("usage-cache.json"))

        let destination = root.appendingPathComponent(SupportDirectory.name, isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let (current, cleanCurrent) = makeDefaults()
        defer { cleanCurrent() }

        XCTAssertTrue(LegacyMigration.run(defaults: current, fileManager: fileManager))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: destination.appendingPathComponent("usage-cache.json").path),
            "An empty destination directory must not count as already migrated"
        )
    }

    /// A file the current install already wrote is never clobbered by the old one.
    func testExistingFileAtTheDestinationWins() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileManager = ScopedFileManager(root: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent(LegacyMigration.legacySupportDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("legacy".utf8).write(to: source.appendingPathComponent("usage-cache.json"))

        let destination = root.appendingPathComponent(SupportDirectory.name, isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let existing = destination.appendingPathComponent("usage-cache.json")
        try Data("current".utf8).write(to: existing)

        let (current, cleanCurrent) = makeDefaults()
        defer { cleanCurrent() }

        XCTAssertFalse(LegacyMigration.run(defaults: current, fileManager: fileManager))
        XCTAssertEqual(try Data(contentsOf: existing), Data("current".utf8))
    }
}

/// Redirects the application support lookup into a temporary directory so the
/// test never touches the real one.
private final class ScopedFileManager: FileManager, @unchecked Sendable {
    private let root: URL

    init(root: URL) {
        self.root = root
        super.init()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func urls(
        for directory: FileManager.SearchPathDirectory,
        in domainMask: FileManager.SearchPathDomainMask
    ) -> [URL] {
        directory == .applicationSupportDirectory
            ? [root]
            : super.urls(for: directory, in: domainMask)
    }
}
