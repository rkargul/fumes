import Foundation

/// Where Claude Code's status line stands relative to Fumes.
public enum ClaudeConnectionState: Sendable, Equatable {
    /// `settings.json` does not point at Fumes' bridge, and never did.
    case notConnected
    case connected
    /// Fumes was connected, but `statusLine` now names something else (or is
    /// gone). Shown as such; never overwritten without being asked.
    case replaced(current: String?)
    /// `settings.json` exists and is not a JSON object. Fumes will not touch it.
    case settingsUnreadable
}

public enum ClaudeConnectError: Error, Sendable, Equatable {
    /// The file is not valid JSON, or is not an object.
    case settingsNotValidJSON
    /// The existing `statusLine` is not a shell command, so Fumes could not keep
    /// running it.
    case existingStatusLineUnsupported
    /// Something else kept changing the file while Fumes tried to write it.
    case settingsChangedWhileWriting
    case writeFailed
    /// Fumes' record of the previous status line is gone or damaged, and no
    /// saved command is left to restore from.
    case originalStatusLineUnknown
    /// The status line now calls Fumes' script itself, so saving it would push
    /// out the command that script runs.
    case statusLineRunsFumes

    public var message: String {
        switch self {
        case .settingsNotValidJSON:
            "~/.claude/settings.json is not valid JSON, so Fumes will not change it. Fix or remove the file, then try again."
        case .existingStatusLineUnsupported:
            "Your existing status line is not a plain command, so Fumes cannot keep running it alongside its own. Nothing was changed."
        case .settingsChangedWhileWriting:
            "~/.claude/settings.json kept changing while Fumes was updating it (Claude Code may be writing to it). Nothing was changed. Try again."
        case .writeFailed:
            "Fumes could not write ~/.claude/settings.json. Nothing was changed."
        case .originalStatusLineUnknown:
            "Fumes cannot tell what your status line was before, so nothing was changed. To finish, edit or remove \"statusLine\" in ~/.claude/settings.json (earlier copies are next to it), then disconnect again."
        case .statusLineRunsFumes:
            "Your status line already runs Fumes' script. Connecting would drop the command Fumes runs from it, so nothing was changed. Remove that call from your status line, then connect again."
        }
    }
}

/// What connecting would do, in words and in the exact JSON, shown before
/// anything is written.
public struct ClaudeConnectPreview: Sendable, Equatable {
    public let settingsPath: String
    /// The whole `statusLine` value that will be written.
    public let statusLineJSON: String
    /// The user's current status line command, which Fumes will keep running.
    public let chainedCommand: String?
    public let backupPrefix: String
}

/// Connects and disconnects Claude Code's status line.
///
/// Only the `statusLine` key of `settings.json` is ever touched. Every other key
/// is preserved, though JSONSerialization may reorder keys and change
/// whitespace, which is why a backup is taken first.
public struct ClaudeStatusLineConnector: Sendable {
    public static let backupInfix = ".fumes-backup-"
    static let keptBackups = 3

    public let settingsURL: URL
    public let paths: ClaudeBridgePaths

    /// Test seam: runs after settings are read and before the modification date
    /// is re-checked, to simulate Claude Code writing at the same moment.
    nonisolated(unsafe) var beforeWriteCheck: (@Sendable () -> Void)?

    public init(settingsURL: URL? = nil, paths: ClaudeBridgePaths = .live) {
        self.settingsURL = settingsURL
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".claude/settings.json")
        self.paths = paths
    }

    private struct Record: Codable {
        /// The `statusLine` value before Fumes, or nil when there was none.
        var original: AnyJSON?
        var installedCommand: String
    }

    /// Minimal wrapper so an arbitrary JSON value round-trips through Codable.
    private struct AnyJSON: Codable {
        let value: Any
        init(_ value: Any) { self.value = value }
        init(from decoder: Decoder) throws {
            let data = try decoder.singleValueContainer().decode(String.self)
            // Damaged content must fail, not read as "there was no status line".
            value = try JSONSerialization.jsonObject(with: Data(data.utf8), options: .fragmentsAllowed)
        }
        func encode(to encoder: Encoder) throws {
            let data = (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])) ?? Data("null".utf8)
            var container = encoder.singleValueContainer()
            try container.encode(String(decoding: data, as: UTF8.self))
        }
    }

    // MARK: - Reading

    private struct Loaded {
        var object: [String: Any]
        var stamp: Stamp?
        var data: Data?
    }

    struct Stamp: Equatable {
        let modified: Date?
        let size: Int?
    }

    private func stamp() -> Stamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: target.path) else { return nil }
        return Stamp(
            modified: attributes[.modificationDate] as? Date,
            size: (attributes[.size] as? NSNumber)?.intValue
        )
    }

    /// Writes go to the real file when `settings.json` is a symlink, as it often
    /// is for people who keep their dotfiles in a repository.
    private var target: URL { settingsURL.resolvingSymlinksInPath() }

    private func load() throws -> Loaded {
        guard FileManager.default.fileExists(atPath: target.path) else {
            return Loaded(object: [:], stamp: nil, data: nil)
        }
        let before = stamp()
        guard let data = try? Data(contentsOf: target) else { throw ClaudeConnectError.writeFailed }
        // An empty file is treated as no settings, which is how Claude Code reads it.
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) {
            return Loaded(object: [:], stamp: before, data: data)
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ClaudeConnectError.settingsNotValidJSON
        }
        return Loaded(object: object, stamp: before, data: data)
    }

    /// Nil when record.json is missing, empty or unparseable. None of those
    /// means there was no status line before.
    private func readRecord() -> Record? {
        guard let data = try? Data(contentsOf: paths.recordURL) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    /// The saved command, when it is the user's and not a way back to Fumes.
    private func savedOriginalCommand() -> String? {
        guard let command = try? String(contentsOf: paths.originalCommandURL, encoding: .utf8),
              !command.isEmpty, !ClaudeBridge.recognizes(command, paths: paths) else { return nil }
        return command
    }

    public func state() -> ClaudeConnectionState {
        guard let loaded = try? load() else { return .settingsUnreadable }
        let statusLine = loaded.object["statusLine"] as? [String: Any]
        let command = statusLine?["command"] as? String
        if let command, ClaudeBridge.recognizes(command, paths: paths) { return .connected }
        // A damaged record still shows that Fumes was connected.
        if FileManager.default.fileExists(atPath: paths.recordURL.path) { return .replaced(current: command) }
        return .notConnected
    }

    // MARK: - Preview

    public func preview() throws -> ClaudeConnectPreview {
        let loaded = try load()
        let (statusLine, chained) = try newStatusLine(from: loaded.object)
        return ClaudeConnectPreview(
            settingsPath: settingsURL.path,
            statusLineJSON: Self.render(["statusLine": statusLine]),
            chainedCommand: chained,
            backupPrefix: settingsURL.lastPathComponent + Self.backupInfix
        )
    }

    /// The `statusLine` value to write, and the user's command to keep running.
    /// Anything the user had in the object (padding, refreshInterval) is kept.
    private func newStatusLine(from settings: [String: Any]) throws -> ([String: Any], String?) {
        var statusLine: [String: Any] = [:]
        var chained: String?
        if let existing = settings["statusLine"] {
            guard let dictionary = existing as? [String: Any] else {
                throw ClaudeConnectError.existingStatusLineUnsupported
            }
            statusLine = dictionary
            if let command = dictionary["command"] as? String, !ClaudeBridge.recognizes(command, paths: paths) {
                guard (dictionary["type"] as? String ?? "command") == "command" else {
                    throw ClaudeConnectError.existingStatusLineUnsupported
                }
                if let saved = savedOriginalCommand(), saved != command,
                   ClaudeBridge.leadsBack(command, paths: paths) {
                    throw ClaudeConnectError.statusLineRunsFumes
                }
                chained = command
            } else if dictionary["command"] == nil, !dictionary.isEmpty,
                      (dictionary["type"] as? String) != "command" {
                throw ClaudeConnectError.existingStatusLineUnsupported
            }
        }
        statusLine["type"] = "command"
        statusLine["command"] = ClaudeBridge.command(for: paths)
        return (statusLine, chained)
    }

    private static func render(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Connect

    public func connect() throws {
        if state() == .connected { return }
        // A bridge from an earlier connection may still be in use, for example by
        // settings that are only unreadable right now. Only undo what this creates.
        let hadBridge = FileManager.default.fileExists(atPath: paths.bridgeDirectory.path)
        try mutate { settings in
            let existing = settings["statusLine"]
            let (statusLine, chained) = try newStatusLine(from: settings)
            let record = Record(
                original: existing.map(AnyJSON.init),
                installedCommand: ClaudeBridge.command(for: paths)
            )
            do {
                try ClaudeBridge.install(
                    paths: paths, originalCommand: chained,
                    record: try JSONEncoder().encode(record)
                )
            } catch {
                throw ClaudeConnectError.writeFailed
            }
            settings["statusLine"] = statusLine
        } onFailure: {
            if !hadBridge { try? FileManager.default.removeItem(at: paths.bridgeDirectory) }
        }
    }

    /// Puts the user's status line back (or removes ours), deletes the reading
    /// and the bridge.
    ///
    /// settings.json is restored first and the bridge removed only after, so the
    /// status line never points at a script that is gone, directly or through a
    /// wrapper, in which case the script is left behind. When settings cannot
    /// be restored, the bridge stays and the error is thrown.
    public func disconnect() throws {
        let current = state()
        let record = readRecord()
        // The user's status line may run the script itself, through a wrapper.
        // Then the script has to outlive the disconnect.
        var scriptStillCalled = false
        switch current {
        case .connected:
            let restored = try statusLineToRestore(from: record)
            if record == nil { try backUpBridge() }
            try mutate { settings in
                switch restored {
                case .value(let original):
                    settings["statusLine"] = original
                case .command(let command):
                    var statusLine = settings["statusLine"] as? [String: Any] ?? [:]
                    statusLine["type"] = "command"
                    statusLine["command"] = command
                    settings["statusLine"] = statusLine
                case .nothing:
                    settings.removeValue(forKey: "statusLine")
                }
            } onFailure: {}
            let now = (try? load())?.object["statusLine"] as? [String: Any]
            if let command = now?["command"] as? String, ClaudeBridge.leadsBack(command, paths: paths) {
                // What was restored is what the script would chain to, so the
                // saved copy goes, or the wrapper would show up twice.
                scriptStillCalled = true
                try backUpBridge()
                try? FileManager.default.removeItem(at: paths.originalCommandURL)
                try? FileManager.default.removeItem(at: paths.recordURL)
            }
        case .settingsUnreadable:
            throw ClaudeConnectError.settingsNotValidJSON
        case .replaced(let command):
            // Settings do not point at us, so there is nothing to restore. A
            // wrapper around the script keeps the saved command it runs.
            if record == nil { try backUpBridge() }
            scriptStillCalled = command.map { ClaudeBridge.leadsBack($0, paths: paths) } ?? false
        case .notConnected:
            // Also how an earlier disconnect leaves things when a wrapper still
            // runs the script, so it has to be looked for here too.
            if record == nil { try backUpBridge() }
            let statusLine = (try? load())?.object["statusLine"] as? [String: Any]
            scriptStillCalled = (statusLine?["command"] as? String).map { ClaudeBridge.leadsBack($0, paths: paths) } ?? false
        }
        ClaudeSnapshotStore(paths: paths).delete()
        if !scriptStillCalled { try? FileManager.default.removeItem(at: paths.bridgeDirectory) }
    }

    private enum Restored {
        case value(Any)
        case command(String)
        case nothing
    }

    private func statusLineToRestore(from record: Record?) throws -> Restored {
        guard let record else {
            guard let command = savedOriginalCommand() else {
                Log.provider.warning("record.json is missing or damaged; leaving the status line as it is")
                throw ClaudeConnectError.originalStatusLineUnknown
            }
            Log.provider.warning("record.json is missing or damaged; restoring the saved status line command")
            return .command(command)
        }
        guard let original = record.original?.value, !(original is NSNull) else { return .nothing }
        if let command = (original as? [String: Any])?["command"] as? String,
           ClaudeBridge.recognizes(command, paths: paths) {
            return .nothing
        }
        return .value(original)
    }

    private func backUpBridge() throws {
        do {
            for url in [paths.originalCommandURL, paths.recordURL] {
                try ClaudeBridge.backUp(url, replacedBy: nil, paths: paths)
            }
        } catch {
            throw ClaudeConnectError.writeFailed
        }
    }

    /// Rewrites a bridge that has gone missing or is out of date, while
    /// settings.json still points at it. Cheap; runs on launch.
    @discardableResult
    public func repairBridgeIfNeeded() -> Bool {
        guard state() == .connected else { return false }
        let hasOriginal = FileManager.default.fileExists(atPath: paths.originalCommandURL.path)
        let record = readRecord()
        if record == nil {
            Log.provider.warning("record.json is missing or damaged; keeping the saved status line command")
        }
        var wantedOriginal: String?
        if let dictionary = record?.original?.value as? [String: Any],
           let command = dictionary["command"] as? String,
           !ClaudeBridge.recognizes(command, paths: paths) {
            wantedOriginal = command
        }
        let scriptOK = FileManager.default.isExecutableFile(atPath: paths.scriptURL.path)
            && ClaudeBridge.isCurrent(paths: paths)
        guard !scriptOK || (!hasOriginal && wantedOriginal != nil) else { return false }
        return (try? ClaudeBridge.install(
            paths: paths, originalCommand: wantedOriginal, record: nil, keepingOriginal: hasOriginal
        )) != nil
    }

    // MARK: - Writing

    /// Read, change, check the file has not moved, back up, write. If the
    /// modification date changed between the read and the write, reads again and
    /// retries once, then refuses.
    private func mutate(
        _ change: (inout [String: Any]) throws -> Void,
        onFailure: () -> Void
    ) throws {
        do {
            for attempt in 0..<2 {
                var loaded = try load()
                try change(&loaded.object)
                let output = try JSONSerialization.data(
                    withJSONObject: loaded.object,
                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                )
                beforeWriteCheck?()
                guard stamp() == loaded.stamp else {
                    if attempt == 0 { continue }
                    throw ClaudeConnectError.settingsChangedWhileWriting
                }
                try backUp(loaded.data)
                try write(output, replacing: loaded.stamp != nil)
                return
            }
        } catch {
            onFailure()
            throw error
        }
    }

    private func write(_ data: Data, replacing exists: Bool) throws {
        let fileManager = FileManager.default
        let permissions = (try? fileManager.attributesOfItem(atPath: target.path)[.posixPermissions]) as? NSNumber
        do {
            try fileManager.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: target, options: .atomic)
            // Atomic writes make a new file, so the mode has to be put back. A
            // file Fumes creates is private, like the rest of ~/.claude.
            try fileManager.setAttributes(
                [.posixPermissions: permissions ?? NSNumber(value: 0o600)], ofItemAtPath: target.path
            )
        } catch {
            throw ClaudeConnectError.writeFailed
        }
    }

    private func backUp(_ data: Data?) throws {
        guard let data else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let name = settingsURL.lastPathComponent + Self.backupInfix + formatter.string(from: Date())
        let directory = target.deletingLastPathComponent()
        let backup = directory.appendingPathComponent(name)
        do {
            try ClaudeBridge.write(data, to: backup, mode: 0o600, fileManager: .default)
        } catch {
            throw ClaudeConnectError.writeFailed
        }
        pruneBackups(in: directory)
    }

    /// Keeps the three most recent. The timestamp sorts as text.
    private func pruneBackups(in directory: URL) {
        let prefix = settingsURL.lastPathComponent + Self.backupInfix
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(prefix) }
            .sorted()
        for name in names.dropLast(Self.keptBackups) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    public func backupURLs() -> [URL] {
        let directory = target.deletingLastPathComponent()
        let prefix = settingsURL.lastPathComponent + Self.backupInfix
        return ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(prefix) }.sorted()
            .map { directory.appendingPathComponent($0) }
    }
}
