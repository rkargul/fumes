import Foundation
import Security

/// The only place credentials are read or written.
///
/// Nothing in this app may put a credential in UserDefaults, a file, or a log
/// line. Keeping all Security framework calls behind this type is what makes
/// that reviewable.
///
/// The methods are async because a Keychain read can block until a human
/// answers a permission dialog, which may be minutes. Running that on Swift
/// concurrency's cooperative pool would tie up one of a small number of threads
/// and can starve everything else in the app.
public protocol KeychainAccessing: Sendable {
    /// - Parameter allowingPrompt: whether macOS may show a permission dialog.
    ///   Pass false everywhere the user did not just ask for something, so that a
    ///   dialog can never appear unannounced during launch or a background
    ///   refresh. A read that would have prompted throws
    ///   `keychainAuthorizationRequired` instead.
    func read(service: String, account: String?, allowingPrompt: Bool) async throws -> Data?
    func write(_ data: Data, service: String, account: String) async throws
    /// - Parameter allowingPrompt: as for `read`. A delete can raise the same
    ///   item-access dialog as a read when the item's ACL no longer recognizes
    ///   this app, and a best-effort cleanup must never be the thing that does.
    func delete(service: String, account: String?, allowingPrompt: Bool) async throws
    /// Service names of every generic password item matching a prefix, **most
    /// recently modified first** and without duplicates. The order is part of the
    /// contract: reading is what can raise a dialog, so callers try the likeliest
    /// item first and stop early.
    func services(matchingPrefix prefix: String) async -> [String]
}

extension KeychainAccessing {
    /// A delete the user asked for, such as disconnecting, where a dialog is
    /// expected rather than a surprise.
    public func delete(service: String, account: String?) async throws {
        try await delete(service: service, account: account, allowingPrompt: true)
    }
}

public struct KeychainStore: KeychainAccessing {
    /// Dedicated queue so a blocking prompt never occupies a cooperative thread.
    ///
    /// Concurrent, not serial. Serial meant an "allow access" dialog sitting
    /// unanswered for minutes also held up every other Keychain read, and
    /// `refreshAll` awaits all providers, so one prompt stalled the rest. Security
    /// framework calls are thread safe, and the volume here is a handful of
    /// operations per refresh.
    private static let queue = DispatchQueue(label: "com.fumes.keychain", attributes: .concurrent)

    /// `kSecUseAuthenticationUI` and `kSecUseAuthenticationUIFail`, spelled out.
    ///
    /// Both constants are marked deprecated since macOS 11, and the replacement
    /// Apple names, `kSecUseAuthenticationContext` with
    /// `LAContext.interactionNotAllowed`, governs biometric and passcode prompts.
    /// It has nothing to say about the legacy Keychain "an app wants to use an
    /// item" dialog, which is the one this app has to avoid triggering. The
    /// deprecated key still does the job, so it is used by value rather than by
    /// symbol to keep the build warning free. `KeychainStoreTests` asserts these
    /// still match the SDK, so an SDK change surfaces as a test failure rather
    /// than as suppression quietly ceasing to work.
    static let useAuthenticationUIKey = "u_AuthUI"
    static let useAuthenticationUIFail = "u_AuthUIF"

    public init() {}

    /// Hops onto the dedicated queue and back.
    private static func perform<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    public func read(
        service: String,
        account: String? = nil,
        allowingPrompt: Bool = true
    ) async throws -> Data? {
        try await Self.perform {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            if let account { query[kSecAttrAccount as String] = account }
            if !allowingPrompt {
                // Fail rather than present UI. The app decides when the user is
                // asked, so a permission dialog cannot appear out of nowhere
                // while the menu bar is simply refreshing.
                query[Self.useAuthenticationUIKey] = Self.useAuthenticationUIFail
            }

            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)

            switch status {
            case errSecSuccess:
                return result as? Data
            case errSecItemNotFound:
                return nil
            case errSecInteractionNotAllowed where !allowingPrompt:
                // We asked it not to prompt and it would have. Nobody has
                // refused anything, so this must not read as a denial.
                Log.authentication.info(
                    "Keychain authorization not yet granted for service \(service, privacy: .public)"
                )
                throw ProviderError.keychainAuthorizationRequired
            case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
                // The user declined the "allow access" prompt, or it could not
                // be shown. This is a refusal, not a missing item.
                Log.authentication.notice("Keychain access denied for service \(service, privacy: .public)")
                throw ProviderError.keychainAccessDenied
            default:
                Log.authentication.error("Keychain read failed, status \(status, privacy: .public)")
                throw ProviderError.unknown
            }
        }
    }

    public func write(_ data: Data, service: String, account: String) async throws {
        try await Self.perform {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            let attributes: [String: Any] = [
                kSecValueData as String: data,
                // ThisDeviceOnly keeps the item out of iCloud Keychain sync. It is
                // not an access control: the file based login keychain does not
                // enforce the attribute.
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]

            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if updateStatus == errSecSuccess { return }

            if updateStatus == errSecItemNotFound {
                var insert = query
                insert.merge(attributes) { current, _ in current }
                var addStatus = SecItemAdd(insert as CFDictionary, nil)
                if addStatus == errSecDuplicateItem {
                    // Another write added it between our update and our add, as
                    // two writes can on this concurrent queue. It exists now,
                    // so updating it once more settles it.
                    addStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
                }
                guard addStatus == errSecSuccess else {
                    Log.authentication.error("Keychain write failed, status \(addStatus, privacy: .public)")
                    throw ProviderError.unknown
                }
                return
            }

            Log.authentication.error("Keychain update failed, status \(updateStatus, privacy: .public)")
            throw ProviderError.unknown
        }
    }

    public func delete(service: String, account: String?, allowingPrompt: Bool) async throws {
        try await Self.perform {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service
            ]
            if let account { query[kSecAttrAccount as String] = account }
            if !allowingPrompt {
                // Same suppression as `read`: fail instead of asking.
                query[Self.useAuthenticationUIKey] = Self.useAuthenticationUIFail
            }

            let status = SecItemDelete(query as CFDictionary)
            switch status {
            case errSecSuccess, errSecItemNotFound:
                return
            case errSecInteractionNotAllowed where !allowingPrompt:
                // Would have asked, and was told not to. Nobody has refused.
                throw ProviderError.keychainAuthorizationRequired
            case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
                throw ProviderError.keychainAccessDenied
            default:
                Log.authentication.error("Keychain delete failed, status \(status, privacy: .public)")
                throw ProviderError.unknown
            }
        }
    }

    public func services(matchingPrefix prefix: String) async -> [String] {
        let result = try? await Self.perform { () -> [String] in
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll
            ]

            var items: CFTypeRef?
            // Attribute-only enumeration does not return secret material and
            // does not trigger the per-item access prompt.
            guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
                  let entries = items as? [[String: Any]] else {
                return []
            }

            // Most recently modified first, so a caller that reads one item tries
            // the likeliest first.
            let ordered = entries
                .compactMap { entry -> (service: String, modified: Date)? in
                    guard let service = entry[kSecAttrService as String] as? String,
                          service.hasPrefix(prefix) else { return nil }
                    let modified = entry[kSecAttrModificationDate as String] as? Date ?? .distantPast
                    return (service, modified)
                }
                // Ties, including missing dates, fall back to the name so the
                // order is the same on every call.
                .sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.service < $1.service }
                .map(\.service)

            // One service can hold items for several accounts; a duplicate name
            // would only spend a second read on the same item.
            var seen = Set<String>()
            return ordered.filter { seen.insert($0).inserted }
        }
        return result ?? []
    }
}
