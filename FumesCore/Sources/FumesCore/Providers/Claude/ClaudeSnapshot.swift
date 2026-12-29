import Foundation

/// What Fumes knows about Claude's limits: the last reading Claude Code's status
/// line handed to the bridge script.
///
/// Four numbers and a timestamp, and nothing else, by construction: the bridge
/// builds the file with `printf` from values it has checked are numeric, so no
/// path, session id, cost or prompt text can reach it. See `ClaudeBridge`.
public struct ClaudeLimitsSnapshot: Sendable, Equatable {
    public struct Window: Sendable, Equatable {
        /// 0 to 100, as Claude Code reports it.
        public let usedPercentage: Double
        public let resetsAt: Date

        public init(usedPercentage: Double, resetsAt: Date) {
            self.usedPercentage = usedPercentage
            self.resetsAt = resetsAt
        }

        /// Claude Code drops a window once it resets, so a window that has
        /// passed is no longer a measurement of anything.
        public func hasReset(now: Date) -> Bool { resetsAt <= now }
    }

    /// When the bridge received it. This is the age of the data: it moves only
    /// while Claude Code is in use, not with Fumes' refresh interval.
    public let receivedAt: Date
    public let fiveHour: Window?
    public let sevenDay: Window?

    public init(receivedAt: Date, fiveHour: Window?, sevenDay: Window?) {
        self.receivedAt = receivedAt
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    /// Windows that have not yet reset.
    public func current(now: Date) -> (fiveHour: Window?, sevenDay: Window?) {
        (
            fiveHour.flatMap { $0.hasReset(now: now) ? nil : $0 },
            sevenDay.flatMap { $0.hasReset(now: now) ? nil : $0 }
        )
    }

    /// Reads the bridge's file. Nil when it is not the shape the bridge writes.
    /// A single unusable window is dropped rather than failing the whole file.
    public static func parse(_ data: Data) -> ClaudeLimitsSnapshot? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let received = finite(object["received_at"]), received > 0 else { return nil }
        return ClaudeLimitsSnapshot(
            receivedAt: Date(timeIntervalSince1970: received),
            fiveHour: window(object["five_hour"]),
            sevenDay: window(object["seven_day"])
        )
    }

    private static func window(_ value: Any?) -> Window? {
        guard let object = value as? [String: Any],
              let used = finite(object["used_percentage"]),
              let resets = finite(object["resets_at"]), resets > 0 else { return nil }
        return Window(
            usedPercentage: min(max(used, 0), 100),
            resetsAt: Date(timeIntervalSince1970: resets)
        )
    }

    /// Booleans are NSNumbers too, and must not read as 1 or 0.
    private static func finite(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }
}

/// Where the bridge and its files live, all under Fumes' own Application
/// Support folder. Injectable so tests never touch the real one.
public struct ClaudeBridgePaths: Sendable, Equatable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public static var live: ClaudeBridgePaths { ClaudeBridgePaths(directory: FumesStorage.directoryURL) }

    /// The bridge's reading, written by the script.
    public var snapshotURL: URL { directory.appendingPathComponent("claude-limits.json") }
    /// Everything the status line command needs to keep working. Nothing here is
    /// removed by clearing cached readings or resetting settings; only
    /// disconnecting Claude removes it, after settings.json has been restored.
    public var bridgeDirectory: URL { directory.appendingPathComponent("bridge", isDirectory: true) }
    public var scriptURL: URL { bridgeDirectory.appendingPathComponent("claude-statusline.sh") }
    /// The user's own status line command, run by the script with the same stdin.
    public var originalCommandURL: URL { bridgeDirectory.appendingPathComponent("original-command") }
    public var recordURL: URL { bridgeDirectory.appendingPathComponent("record.json") }
    /// Earlier versions of the two files above. Outlives a disconnect.
    public var backupDirectory: URL { directory.appendingPathComponent("status-line-backups", isDirectory: true) }
}

/// Reads and removes the snapshot. A cheap file read, so it is safe on the
/// refresh schedule.
public struct ClaudeSnapshotStore: Sendable {
    public let paths: ClaudeBridgePaths

    public init(paths: ClaudeBridgePaths = .live) { self.paths = paths }

    public func read() -> ClaudeLimitsSnapshot? {
        guard let data = try? Data(contentsOf: paths.snapshotURL) else { return nil }
        return ClaudeLimitsSnapshot.parse(data)
    }

    public func delete() {
        try? FileManager.default.removeItem(at: paths.snapshotURL)
    }
}
