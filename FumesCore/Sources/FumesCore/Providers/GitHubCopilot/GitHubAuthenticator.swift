import Foundation

/// How a GitHub token was obtained. Persisted alongside the token so the UI can
/// explain where the credential came from and how to replace it.
public enum GitHubCredentialSource: String, Codable, Sendable {
    case githubCLI
    case manualToken

    public var displayName: String {
        switch self {
        case .githubCLI: "Imported from GitHub CLI"
        case .manualToken: "Personal access token"
        }
    }
}

/// The ways to acquire a GitHub token when connecting Copilot.
public enum GitHubConnectMethod: Sendable {
    case githubCLI
    case manualToken(String)
}

public enum GitHubAuthError: Error, Sendable, Equatable {
    case githubCLINotAvailable
}

/// Owns GitHub credentials: acquiring them, storing them, removing them.
public actor GitHubAuthenticator {
    static let keychainService = "com.fumes.github"
    static let keychainAccount = "oauth-token"

    private let keychain: any KeychainAccessing
    private let cliTokenReader: @Sendable () async -> String?

    /// Last credential read, held in memory only.
    ///
    /// Without this cache every refresh made a Keychain round trip for a value
    /// that had not changed. A GitHub OAuth token carries no local expiry, so age is the only
    /// bound available; revocation surfaces as a 401 and drops the cache.
    private var cache = CredentialCache<StoredCredential>(maxAge: 15 * 60)

    /// Bumped when the token is replaced or removed, so an answer to a request
    /// made with the previous one can be told apart.
    private(set) var tokenChanges = 0

    public init(
        keychain: any KeychainAccessing = KeychainStore(),
        cliTokenReader: @escaping @Sendable () async -> String? = GitHubCLIToken.read
    ) {
        self.keychain = keychain
        self.cliTokenReader = cliTokenReader
    }

    // MARK: - Stored credential

    struct StoredCredential: Codable, Sendable {
        let token: String
        let source: GitHubCredentialSource
    }

    /// - Parameter allowingPrompt: whether macOS may show a Keychain dialog.
    ///   Only a read the user asked for passes true. Even our own item can stop
    ///   matching its access list when an ad-hoc rebuild changes the code
    ///   signature, and a dialog during launch or a timer refresh would be
    ///   unannounced. Such a read throws `keychainAuthorizationRequired` instead.
    func credential(allowingPrompt: Bool = false, now: Date = Date()) async throws -> StoredCredential? {
        if let cached = cache.value(now: now) { return cached }

        // The read suspends, and a disconnect can land meanwhile. Only a read
        // that began in the current generation may be cached.
        let generation = cache.generation
        let data = try await keychain.read(
            service: Self.keychainService, account: Self.keychainAccount, allowingPrompt: allowingPrompt
        )
        guard let data,
              let decoded = try? JSONDecoder().decode(StoredCredential.self, from: data),
              CredentialToken.isValid(decoded.token) else {
            if cache.generation == generation { cache.clear() }
            return nil
        }

        cache.store(decoded, readAt: now, startedIn: generation)
        return decoded
    }

    /// Forces the next read back to the Keychain. Called when GitHub rejects the
    /// token, which is the one case where the cached value is known to be worthless.
    public func invalidateCache() {
        cache.invalidate()
    }

    func store(token: String, source: GitHubCredentialSource, now: Date = Date()) async throws {
        guard CredentialToken.isValid(token) else { throw ProviderError.notAuthenticated }
        let credential = StoredCredential(token: token, source: source)
        let data = try JSONEncoder().encode(credential)
        try await keychain.write(data, service: Self.keychainService, account: Self.keychainAccount)
        // A read that began before the write holds the token just replaced.
        cache.advanceGeneration()
        cache.store(credential, readAt: now)
        tokenChanges += 1
        Log.authentication.info("Stored GitHub credential \(Log.redact(token), privacy: .public) from \(source.rawValue, privacy: .public)")
    }

    /// Where the stored token came from, for display in Settings.
    ///
    /// `StoredCredential` stays internal so the token itself cannot leak into
    /// the app target. Only the provenance crosses the boundary. Never prompts:
    /// a credential that cannot be read without a dialog simply has no source to
    /// show.
    public func credentialSource() async -> GitHubCredentialSource? {
        ((try? await credential()) ?? nil)?.source
    }

    public func status() async -> AuthenticationStatus {
        // A GitHub OAuth token has no local expiry, so possession is the only
        // signal available without spending a request. Revocation surfaces as a
        // 401 at fetch time and is mapped to `.unauthorized` there.
        //
        // Never prompts. An item that exists but cannot be read without a dialog
        // is still a connection: reporting it as missing would invite a
        // reconnect that overwrites a good item.
        do {
            return try await credential() == nil ? .notAuthenticated : .authenticated
        } catch ProviderError.keychainAuthorizationRequired, ProviderError.keychainAccessDenied {
            return .authenticated
        } catch {
            return .notAuthenticated
        }
    }

    public func disconnect() async {
        try? await disconnectThrowing()
    }

    /// Throws when the token is still in the Keychain, for example because the
    /// user refused the dialog macOS showed.
    func disconnectThrowing() async throws {
        cache.invalidate()
        tokenChanges += 1
        do {
            try await keychain.delete(service: Self.keychainService, account: Self.keychainAccount)
            Log.authentication.info("Disconnected GitHub credential")
        } catch {
            Log.authentication.error("Could not delete the GitHub credential: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    // MARK: - GitHub CLI import

    /// Verified working against `copilot_internal/user`: a standard `gho_`
    /// OAuth token from `gh` is accepted, no editor client ID required.
    public func importFromGitHubCLI() async throws {
        guard let token = await cliTokenReader(), !token.isEmpty else {
            throw GitHubAuthError.githubCLINotAvailable
        }
        try await store(token: token, source: .githubCLI)
    }

    public func useManualToken(_ token: String) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProviderError.notAuthenticated }
        try await store(token: trimmed, source: .manualToken)
    }

}

/// Reads the token held by the GitHub CLI, when it is installed and logged in.
///
/// Async, and bounded by a timeout, because this used to run `Process` and block
/// on its output synchronously inside the actor, occupying one of the cooperative
/// pool's small number of threads for as long as `gh` took to answer.
public enum GitHubCLIToken {
    /// Variables that make `gh` answer with some other token: one from the
    /// environment, or one for another host. The token is sent to api.github.com,
    /// so it must be the one `gh` holds for that host.
    static let overridingVariables: Set<String> = [
        "GH_TOKEN", "GITHUB_TOKEN", "GH_HOST", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"
    ]

    static func environment(from base: [String: String]) -> [String: String] {
        base.filter { !overridingVariables.contains($0.key) }
    }

    public static func read() async -> String? {
        guard let path = ExternalTool.gh.locate() else { return nil }
        return await Subprocess.run(
            executablePath: path,
            arguments: ["auth", "token", "--hostname", "github.com"],
            environment: environment(from: ProcessInfo.processInfo.environment)
        )
    }
}
