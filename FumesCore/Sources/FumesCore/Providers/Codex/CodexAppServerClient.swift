import Foundation

/// The only type that knows how Codex usage is read.
///
/// Asks the Codex CLI rather than OpenAI: `codex app-server` is the JSON-RPC
/// interface Codex provides for editor integrations, and it owns the sign-in
/// and its refresh, so no Codex credential is ever read by this app. Its
/// protocol is marked experimental, which makes this file the entire blast
/// radius of a change to it.
struct CodexAppServerClient: Sendable {
    private static let accountRequestID = 2
    private static let rateLimitsRequestID = 3

    private let locateExecutable: @Sendable () -> String?
    private let timeout: TimeInterval

    init(
        timeout: TimeInterval = 15,
        locateExecutable: @escaping @Sendable () -> String? = { ExternalTool.codex.locate() }
    ) {
        self.timeout = timeout
        self.locateExecutable = locateExecutable
    }

    var isInstalled: Bool { locateExecutable() != nil }

    func fetchUsage(now: Date = Date()) async throws -> ProviderUsage {
        guard let path = locateExecutable() else {
            throw ProviderError.unsupportedAccount(
                reason: "The Codex CLI was not found. Install it and sign in, or choose its location in Settings, Providers."
            )
        }

        let expected: Set = [Self.accountRequestID, Self.rateLimitsRequestID]
        guard let lines = await Subprocess.exchange(
            executablePath: path,
            arguments: ["app-server"],
            input: Self.requests,
            environment: Self.environment(for: path),
            timeout: timeout,
            isComplete: { expected.isSubset(of: Self.responseIDs(in: $0)) }
        ) else {
            Log.provider.error("Codex app-server did not answer")
            throw ProviderError.unavailable
        }

        return try Self.interpret(lines, now: now)
    }

    static func interpret(_ lines: [String], now: Date) throws -> ProviderUsage {
        // Indexed once: each lookup used to re-decode every line.
        let decoder = JSONDecoder()
        let replies = Self.replies(in: lines, decoder: decoder)
        let account: RPCResponse<CodexAccountResponse> = try response(
            accountRequestID, in: replies, decoder: decoder
        )
        try rejectUnsupportedProtocol(account.error, method: "account/read")
        guard let signedIn = account.result?.account else {
            throw account.error == nil
                ? ProviderError.unsupportedAccount(reason: "Codex is not signed in. Run `codex login`, then retry.")
                : ProviderError.unavailable
        }
        guard signedIn.type == "chatgpt" else {
            throw ProviderError.unsupportedAccount(
                reason: "Codex is signed in with an API key or a cloud provider. Usage limits are only reported for a ChatGPT sign-in."
            )
        }

        let limits: RPCResponse<CodexRateLimitsResponse> = try response(
            rateLimitsRequestID, in: replies, decoder: decoder
        )
        try rejectUnsupportedProtocol(limits.error, method: "account/rateLimits/read")
        guard let result = limits.result else {
            Log.provider.error(
                "Codex refused the rate limit read, code \(limits.error?.code.map(String.init) ?? "none", privacy: .public): \(limits.error?.message ?? "no reason", privacy: .private)"
            )
            throw ProviderError.unavailable
        }
        return CodexUsageMapper.map(result, accountPlan: signedIn.planType, now: now)
    }

    // MARK: - JSON-RPC

    /// Sent in one go: the server reads requests in order, so nothing needs to
    /// wait for `initialize` to be answered.
    private static let requests: Data = {
        let messages: [[String: Any]] = [
            [
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": [
                    "clientInfo": [
                        "name": ClientIdentity.codexClientName,
                        "title": "Fumes",
                        "version": ClientIdentity.appVersion
                    ]
                ]
            ],
            ["jsonrpc": "2.0", "method": "initialized"],
            [
                "jsonrpc": "2.0", "id": accountRequestID, "method": "account/read",
                "params": ["refreshToken": false]
            ],
            ["jsonrpc": "2.0", "id": rateLimitsRequestID, "method": "account/rateLimits/read"]
        ]
        return messages.reduce(into: Data()) { data, message in
            // Literal dictionaries of strings and numbers always serialize.
            data.append(try! JSONSerialization.data(withJSONObject: message))
            data.append(UInt8(ascii: "\n"))
        }
    }()

    /// A GUI app inherits launchd's minimal PATH, which leaves out Homebrew. An
    /// npm installed `codex` is a Node script, and could not find `node` without
    /// this.
    private static func environment(for path: String) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = ExternalTool.searchPath(for: path, inherited: environment["PATH"])
        return environment
    }

    /// Requests the server sends us also carry an id, from its own sequence, so
    /// only a message without a method is a reply.
    private struct RPCEnvelope: Decodable {
        let id: Int?
        let method: String?

        var replyID: Int? { method == nil ? id : nil }
    }

    private struct RPCResponse<Result: Decodable>: Decodable {
        let id: Int?
        let result: Result?
        let error: RPCError?
    }

    private struct RPCError: Decodable {
        let code: Int?
        let message: String?
    }

    /// JSON-RPC's "method not found" and "invalid params".
    static let protocolMismatchCodes: Set = [-32601, -32602]

    static let unsupportedVersionMessage =
        "This version of the Codex CLI isn't supported. Update Codex, or check for a newer version of Fumes."

    /// Either code on one of our two reads means the installed Codex speaks a
    /// different version of the app-server protocol than this file does.
    ///
    /// Reported as such rather than as `.unavailable`, which called Codex
    /// unreachable and backed off as if waiting could help. The protocol is
    /// marked experimental, so this is the expected way for it to break.
    private static func rejectUnsupportedProtocol(_ error: RPCError?, method: String) throws {
        guard let code = error?.code, protocolMismatchCodes.contains(code) else { return }
        Log.provider.error(
            "Codex rejected \(method, privacy: .public) with code \(code, privacy: .public)"
        )
        throw ProviderError.incompatible(reason: unsupportedVersionMessage)
    }

    /// Each line is decoded once, with one decoder, rather than once per line
    /// per lookup.
    private static func replies(
        in lines: [String], decoder: JSONDecoder = JSONDecoder()
    ) -> [Int: String] {
        var result: [Int: String] = [:]
        for line in lines {
            guard let id = (try? decoder.decode(RPCEnvelope.self, from: Data(line.utf8)))?.replyID,
                  result[id] == nil else { continue }
            result[id] = line
        }
        return result
    }

    private static func responseIDs(in lines: [String]) -> Set<Int> {
        Set(replies(in: lines).keys)
    }

    private static func response<Result: Decodable>(
        _ id: Int, in replies: [Int: String], decoder: JSONDecoder
    ) throws -> RPCResponse<Result> {
        guard let line = replies[id],
              let decoded = try? decoder.decode(RPCResponse<Result>.self, from: Data(line.utf8)) else {
            Log.provider.error("Codex response \(id) did not decode")
            throw ProviderError.malformedResponse
        }
        return decoded
    }
}
