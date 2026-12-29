import Foundation

/// A command line tool Fumes runs: where it looks by itself, and the location
/// the user chose instead.
///
/// A choice replaces the search rather than adding to it, so what runs is
/// exactly what Settings shows. It is a path, not a secret, and lives in
/// UserDefaults under its own key.
public enum ExternalTool: String, CaseIterable, Sendable {
    case codex
    case gh

    var candidatePaths: [String] {
        switch self {
        // The ChatGPT desktop app bundles its own copy, so a user without a
        // separately installed CLI is still covered.
        case .codex: [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        ]
        case .gh: ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        }
    }

    private var key: String { "toolPath.\(rawValue)" }

    public func chosenPath(in defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key)
    }

    /// Nil goes back to searching. False, changing nothing, when the file could
    /// not be run: not executable, or something other users can modify.
    @discardableResult
    public func choose(_ path: String?, in defaults: UserDefaults = .standard) -> Bool {
        guard let path else {
            defaults.removeObject(forKey: key)
            return true
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
              Subprocess.firstExecutable(among: [path]) != nil else { return false }
        defaults.set(path, forKey: key)
        return true
    }

    /// The executable to run, or nil. Checked again on every use.
    public func locate(in defaults: UserDefaults = .standard) -> String? {
        Subprocess.firstExecutable(among: chosenPath(in: defaults).map { [$0] } ?? candidatePaths)
    }

    /// `PATH` for running `executable`. An app started from Finder has a bare
    /// one, and an npm install is a script that needs the `node` beside it.
    static func searchPath(for executable: String, inherited: String?) -> String {
        [(executable as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin", inherited ?? "/usr/bin:/bin"]
            .joined(separator: ":")
    }
}
