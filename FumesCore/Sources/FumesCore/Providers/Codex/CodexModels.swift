import Foundation

/// Result of the app-server's `account/read`.
struct CodexAccountResponse: Decodable, Sendable {
    let account: CodexAccount?
}

struct CodexAccount: Decodable, Sendable {
    /// `chatgpt`, `apiKey`, `amazonBedrock` or `gcp`. Only a ChatGPT sign-in has
    /// usage limits to report.
    let type: String?
    let planType: String?
}

/// Result of the app-server's `account/rateLimits/read`.
///
/// Every field is optional: the protocol is marked experimental, and a missing
/// key must degrade one row rather than fail the whole read.
struct CodexRateLimitsResponse: Decodable, Sendable {
    /// The single bucket view Codex keeps for older clients.
    let rateLimits: CodexRateLimitSnapshot?
    /// One bucket per metered limit, for example `codex`. Values may be null.
    let rateLimitsByLimitId: [String: CodexRateLimitSnapshot?]?
    let rateLimitResetCredits: CodexResetCreditsSummary?
}

struct CodexRateLimitSnapshot: Decodable, Sendable {
    let limitId: String?
    let limitName: String?
    let primary: CodexRateLimitWindow?
    let secondary: CodexRateLimitWindow?
    let credits: CodexCredits?
    let planType: String?
}

struct CodexRateLimitWindow: Decodable, Sendable {
    let usedPercent: Double?
    let windowDurationMins: Int?
    /// Unix seconds.
    let resetsAt: Double?
}

struct CodexCredits: Decodable, Sendable {
    let hasCredits: Bool?
    let unlimited: Bool?
    /// A decimal string, not a number.
    let balance: String?
}

struct CodexResetCreditsSummary: Decodable, Sendable {
    let availableCount: Int?
    /// May be capped by the backend, so can be shorter than `availableCount`.
    let credits: [CodexResetCredit]?
}

struct CodexResetCredit: Decodable, Sendable {
    let status: String?
    /// Unix seconds, nil when the credit does not expire.
    let expiresAt: Double?
}

/// Maps the app-server's wire format onto the normalized model.
enum CodexUsageMapper {
    /// The bucket every plan has. Others are model specific.
    static let defaultLimitID = "codex"

    static func map(
        _ response: CodexRateLimitsResponse,
        accountPlan: String?,
        now: Date
    ) -> ProviderUsage {
        let buckets = buckets(in: response)
        let usageLimits = buckets.flatMap { limits(bucketID: $0.id, snapshot: $0.snapshot) }
        let main = response.rateLimits ?? buckets.first?.snapshot

        return ProviderUsage(
            providerID: .codex,
            limits: usageLimits,
            fetchedAt: now,
            planName: (main?.planType ?? accountPlan).flatMap(planDisplayName),
            unavailableReason: usageLimits.isEmpty
                ? "Codex did not report any usage limits for this account."
                : nil,
            details: [
                creditsDetail(main?.credits),
                resetCreditsDetail(response.rateLimitResetCredits)
            ].compactMap { $0 }
        )
    }

    /// The default bucket first, then the rest alphabetically, so a bucket
    /// Codex adds later still appears.
    private static func buckets(
        in response: CodexRateLimitsResponse
    ) -> [(id: String, snapshot: CodexRateLimitSnapshot)] {
        let byID = (response.rateLimitsByLimitId ?? [:]).compactMapValues { $0 }
        guard !byID.isEmpty else {
            return response.rateLimits.map { [($0.limitId ?? defaultLimitID, $0)] } ?? []
        }
        return byID
            .sorted { lhs, rhs in
                let left = lhs.key == defaultLimitID
                let right = rhs.key == defaultLimitID
                return left == right ? lhs.key < rhs.key : left
            }
            .map { ($0.key, $0.value) }
    }

    private static func limits(bucketID: String, snapshot: CodexRateLimitSnapshot) -> [UsageLimit] {
        let scope = bucketID == defaultLimitID ? nil : (snapshot.limitName ?? bucketID)

        return [("primary", snapshot.primary), ("secondary", snapshot.secondary)]
            .compactMap { slot, window in
                guard let window, let used = WireNumber.finite(window.usedPercent) else { return nil }
                let base = windowName(minutes: window.windowDurationMins)
                return UsageLimit(
                    id: "\(bucketID):\(slot)",
                    name: scope.map { "\(base) (\($0))" } ?? base,
                    percentage: used,
                    resetDate: WireNumber.date(epochSeconds: window.resetsAt),
                    unit: .percentage,
                    window: cadence(minutes: window.windowDurationMins),
                    windowLength: window.windowDurationMins.flatMap { $0 > 0 ? TimeInterval($0) * 60 : nil }
                )
            }
    }

    /// Codex states each window's length, so this is read rather than guessed.
    /// A length matching no known cadence stays nil.
    static func cadence(minutes: Int?) -> UsageWindow? {
        guard let minutes, minutes > 0 else { return nil }
        return switch minutes {
        case ..<1440: .session
        case 10080: .weekly
        case 40320...44640: .monthly
        default: nil
        }
    }

    static func windowName(minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "Usage limit" }
        if minutes == 10080 { return "Weekly" }
        if minutes < 1440 {
            return minutes % 60 == 0 ? "\(minutes / 60)-hour session" : "\(minutes)-minute session"
        }
        return minutes % 1440 == 0 ? "\(minutes / 1440)-day window" : "\(minutes / 60)-hour window"
    }

    static func planDisplayName(_ raw: String) -> String? {
        switch raw {
        case "unknown": nil
        case "free": "ChatGPT Free"
        case "go": "ChatGPT Go"
        case "plus": "ChatGPT Plus"
        case "pro": "ChatGPT Pro"
        case "team", "business": "ChatGPT Business"
        case "enterprise": "ChatGPT Enterprise"
        case "edu": "ChatGPT Edu"
        default: raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Purchased credits, shown only when the account has some, since a zero
    /// row would read as something running out.
    static func creditsDetail(_ credits: CodexCredits?, locale: Locale = .current) -> UsageDetail? {
        guard let credits else { return nil }
        if credits.unlimited == true {
            return UsageDetail(id: "credits", label: "Credits", value: "Unlimited")
        }
        guard credits.hasCredits == true, let balance = credits.balance else { return nil }

        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        formatter.maximumFractionDigits = 2
        let value = Double(balance)
            .flatMap { formatter.string(from: NSNumber(value: $0)) } ?? balance
        return UsageDetail(id: "credits", label: "Credits", value: "\(value) left")
    }

    /// Free full resets Codex grants, which the user can spend to clear a limit.
    static func resetCreditsDetail(_ summary: CodexResetCreditsSummary?) -> UsageDetail? {
        guard let count = summary?.availableCount, count > 0 else { return nil }
        let soonest = summary?.credits?
            .filter { $0.status == "available" }
            .compactMap { WireNumber.date(epochSeconds: $0.expiresAt) }
            .min()
        return UsageDetail(
            id: "reset_credits",
            label: "Limit resets",
            value: "\(count) available",
            expiresAt: soonest
        )
    }
}
