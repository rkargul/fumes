import Foundation

/// Carries settings and history across the rename from AI Usage Bar to Fumes.
///
/// Three storage locations are keyed on the bundle identifier or the old
/// product name, so renaming moved all of them:
///
/// - `UserDefaults` domain `com.aiusagebar.app`, holding preferences and which
///   notification thresholds have already fired
/// - `Application Support/AIUsageBar`, holding the usage cache and 30 day history
/// - the Keychain item `com.aiusagebar.github`, holding the GitHub token
///
/// The first two are moved here. The Keychain item is deliberately left behind:
/// reading it would trigger a permission prompt, and its access list belongs to
/// a long-dead ad hoc signed build anyway, so re-importing from the GitHub CLI
/// is both quicker for the user and cleaner.
///
/// Idempotent and safe to run on every launch: each step is skipped once the
/// destination exists.
public enum LegacyMigration {
    static let legacyDefaultsDomain = "com.aiusagebar.app"
    static let legacySupportDirectory = "AIUsageBar"

    /// - Returns: true when something was actually migrated.
    @discardableResult
    public static func run(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> Bool {
        let movedFiles = migrateSupportDirectory(fileManager: fileManager)
        let movedDefaults = migrateDefaults(into: defaults)

        if movedFiles || movedDefaults {
            Log.app.info("Migrated data from the previous app identity")
        }
        return movedFiles || movedDefaults
    }

    // MARK: - UserDefaults

    private static func migrateDefaults(into defaults: UserDefaults) -> Bool {
        guard let legacy = UserDefaults(suiteName: legacyDefaultsDomain) else { return false }

        var migrated = false
        // Only these two. Anything else in that domain is not ours to move.
        for key in ["preferences", "notificationThresholdState"] {
            // Never overwrite: the current domain always wins, which is what
            // makes running this on every launch harmless.
            guard defaults.object(forKey: key) == nil,
                  let value = legacy.object(forKey: key) else { continue }
            defaults.set(value, forKey: key)
            migrated = true
        }
        return migrated
    }

    // MARK: - Application Support

    /// Copied file by file rather than as a whole directory.
    ///
    /// Treating the mere existence of the destination directory as "already
    /// migrated" made the outcome depend on call ordering: anything that named a
    /// path under `Application Support/Fumes` created the directory as a side
    /// effect, and this then skipped silently, discarding the previous install's
    /// data. Per-file copying is idempotent whatever ran first.
    private static func migrateSupportDirectory(fileManager: FileManager) -> Bool {
        guard let base = fileManager.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { return false }

        let source = base.appendingPathComponent(legacySupportDirectory, isDirectory: true)
        let destination = base.appendingPathComponent(SupportDirectory.name, isDirectory: true)

        guard let names = try? fileManager.contentsOfDirectory(atPath: source.path),
              !names.isEmpty else { return false }

        var migrated = false
        for name in names {
            let from = source.appendingPathComponent(name)
            let to = destination.appendingPathComponent(name)
            // Never overwrite. The current install always wins, which is what
            // makes running this on every launch harmless.
            guard !fileManager.fileExists(atPath: to.path) else { continue }

            do {
                try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
                // Copy rather than move, so a half-finished migration cannot
                // destroy the only copy of the data.
                try fileManager.copyItem(at: from, to: to)
                migrated = true
            } catch {
                Log.app.error("Could not migrate a file from the previous support directory")
            }
        }
        return migrated
    }
}
