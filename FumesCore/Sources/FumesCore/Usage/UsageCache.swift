import Foundation

/// Last known good usage per provider, persisted so a relaunch shows numbers
/// immediately instead of an empty popover while the first request runs.
///
/// Only normalized values are stored. Raw provider responses are never written
/// to disk: they are larger, they change shape, and they may carry account
/// detail this app has no reason to keep.
public actor UsageCache {
    private let fileURL: URL
    private var entries: [ProviderID: ProviderUsage] = [:]
    /// What the file currently holds, to tell whether a store changes anything.
    private var persisted: [ProviderID: ProviderUsage] = [:]
    private var hasLoaded = false

    /// Does no file access. Reading the cache is `load()`.
    ///
    /// An actor's `init` is nonisolated and runs synchronously on whoever calls
    /// it, and this one is a default argument on `UsageManager.init`, so the
    /// expression is evaluated at the call site: the main actor, during
    /// `applicationDidFinishLaunching`. Reading and decoding here put file IO on
    /// the main thread before the status item was even installed.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
    }

    /// Reads the backing file. Call once, before anything primes from the cache.
    ///
    /// Idempotent, and it never overwrites an entry already held in memory, so a
    /// store that somehow beat the load is not undone by it.
    public func load() {
        guard !hasLoaded else { return }
        hasLoaded = true
        let onDisk = Self.decode(from: fileURL)
        persisted = onDisk
        entries = onDisk.merging(entries) { _, inMemory in inMemory }
    }

    /// Deliberately does not create the directory. `LegacyMigration` treats the
    /// destination as evidence of a previous install, so creating it as a side
    /// effect of naming a file would defeat the migration.
    static func defaultFileURL() -> URL {
        Self.directoryURL().appendingPathComponent("usage-cache.json")
    }

    static func directoryURL() -> URL {
        FumesStorage.directoryURL
    }

    public func usage(for provider: ProviderID) -> ProviderUsage? {
        entries[provider]
    }

    /// How old the persisted reading may get before an otherwise identical one
    /// is written again, so a relaunch still shows a believable "updated" time.
    private static let persistRefreshAge: TimeInterval = 10 * 60

    public func store(_ usage: ProviderUsage) {
        entries[usage.providerID] = usage
        // Skip the disk write when only the fetch time moved, and not far from
        // what is already on disk.
        if let written = persisted[usage.providerID], Self.sameContent(written, usage),
           usage.fetchedAt.timeIntervalSince(written.fetchedAt) < Self.persistRefreshAge {
            return
        }
        persisted[usage.providerID] = usage
        persist()
    }

    private static func sameContent(_ a: ProviderUsage, _ b: ProviderUsage) -> Bool {
        a.providerID == b.providerID && a.limits == b.limits && a.planName == b.planName
            && a.unavailableReason == b.unavailableReason && a.details == b.details
    }

    public func remove(_ provider: ProviderID) {
        entries[provider] = nil
        persisted[provider] = nil
        persist()
    }

    private static func decode(from url: URL) -> [ProviderID: ProviderUsage] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: ProviderUsage].self, from: data) else {
            return [:]
        }
        return decoded.reduce(into: [:]) { result, pair in
            if let id = ProviderID(rawValue: pair.key) { result[id] = pair.value }
        }
    }

    private func persist() {
        let encodable = entries.reduce(into: [String: ProviderUsage]()) { result, pair in
            result[pair.key.rawValue] = pair.value
        }
        guard let data = try? JSONEncoder().encode(encodable) else { return }
        // Created here rather than when the URL is named, so that merely
        // constructing a cache cannot make an upgrading install look migrated.
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }
}
