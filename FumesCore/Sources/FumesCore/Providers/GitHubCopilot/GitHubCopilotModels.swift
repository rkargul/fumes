import Foundation

/// Wire format of `GET https://api.github.com/copilot_internal/user`.
///
/// Undocumented as an HTTP endpoint, though the same data is exposed through
/// the documented Copilot SDK `account.getQuota`. See docs/provider-research.md.
///
/// Every field is optional. GitHub adds and removes keys here without notice,
/// and a missing key must degrade one row rather than fail the whole read.
struct CopilotUserResponse: Decodable, Sendable {
    let login: String?
    let copilotPlan: String?
    let accessTypeSku: String?
    let quotaResetDate: String?
    let quotaResetDateUTC: String?
    let organizationLoginList: [String]?
    let tokenBasedBilling: Bool?
    let quotaSnapshots: [String: CopilotQuotaSnapshot]?

    enum CodingKeys: String, CodingKey {
        case login
        case copilotPlan = "copilot_plan"
        case accessTypeSku = "access_type_sku"
        case quotaResetDate = "quota_reset_date"
        case quotaResetDateUTC = "quota_reset_date_utc"
        case organizationLoginList = "organization_login_list"
        case tokenBasedBilling = "token_based_billing"
        case quotaSnapshots = "quota_snapshots"
    }
}

struct CopilotQuotaSnapshot: Decodable, Sendable {
    let quotaId: String?
    /// Remaining, not used. Inverted when mapping to `UsageLimit`.
    let percentRemaining: Double?
    let entitlement: Double?
    let remaining: Double?
    let creditsUsed: Double?
    let unlimited: Bool?
    let hasQuota: Bool?
    let overagePermitted: Bool?
    let overageCount: Double?
    let tokenBasedBilling: Bool?

    enum CodingKeys: String, CodingKey {
        case quotaId = "quota_id"
        case percentRemaining = "percent_remaining"
        case entitlement
        case remaining
        case creditsUsed = "credits_used"
        case unlimited
        case hasQuota = "has_quota"
        case overagePermitted = "overage_permitted"
        case overageCount = "overage_count"
        case tokenBasedBilling = "token_based_billing"
    }
}

/// Maps GitHub's wire format onto the normalized model.
enum CopilotUsageMapper {
    /// Order the popover shows quotas in. Anything unrecognized is appended
    /// alphabetically, so a new quota type from GitHub still appears.
    private static let preferredOrder = ["premium_interactions", "chat", "completions"]

    static func map(_ response: CopilotUserResponse, now: Date) -> ProviderUsage {
        let resetDate = parseResetDate(response)
        let snapshots = response.quotaSnapshots ?? [:]

        let limits: [UsageLimit] = snapshots
            .sorted { lhs, rhs in
                let l = preferredOrder.firstIndex(of: lhs.key) ?? Int.max
                let r = preferredOrder.firstIndex(of: rhs.key) ?? Int.max
                return l == r ? lhs.key < rhs.key : l < r
            }
            .compactMap { key, snapshot in
                map(key: key, snapshot: snapshot, resetDate: resetDate)
            }

        // A plan that reports no quota at all is a real state, not an error.
        // Organization managed seats are the common case here.
        let unavailable: String? = limits.isEmpty
            ? "GitHub did not report any quota for this account. This is expected when a Copilot license is fully managed by an organization."
            : nil

        return ProviderUsage(
            providerID: .githubCopilot,
            limits: limits,
            fetchedAt: now,
            planName: response.copilotPlan.map(planDisplayName),
            unavailableReason: unavailable
        )
    }

    private static func map(key: String, snapshot: CopilotQuotaSnapshot, resetDate: Date?) -> UsageLimit? {
        // Numbers are untrusted: a non-finite or absurd one is dropped here, so
        // nothing downstream has to defend against it.
        let percentRemaining = WireNumber.finite(snapshot.percentRemaining)
        let entitlementValue = WireNumber.finite(snapshot.entitlement)
        let remainingValue = WireNumber.finite(snapshot.remaining)
        let creditsUsedValue = WireNumber.finite(snapshot.creditsUsed)

        // `has_quota: false` means this quota does not apply to the plan.
        if snapshot.hasQuota == false { return nil }

        let isUnlimited = snapshot.unlimited ?? false
        let usesCredits = snapshot.tokenBasedBilling ?? false

        // GitHub reports remaining; the app reports used.
        let usedPercentage = isUnlimited ? nil : percentRemaining.map { 100 - $0 }

        // `credits_used` is authoritative under token billing. Otherwise derive
        // used from entitlement minus remaining, and only when both are present.
        let used: Double? = if usesCredits, let creditsUsed = creditsUsedValue {
            creditsUsed
        } else if let entitlement = entitlementValue, let remaining = remainingValue, entitlement > 0 {
            entitlement - remaining
        } else {
            nil
        }

        let limit: Double? = {
            guard let entitlement = entitlementValue, entitlement > 0 else { return nil }
            return entitlement
        }()

        // `percent_remaining` goes negative once a plan is spending on overage,
        // and `UsageLimit` clamps that back to 100% so the progress bar stays
        // meaningful. Carrying the overage separately is what stops an account
        // being billed for extra reading as a flat "100% used, 0% remaining".
        let overage: Double? = {
            guard snapshot.overagePermitted == true,
                  let count = WireNumber.count(snapshot.overageCount), count > 0 else { return nil }
            return count
        }()

        return UsageLimit(
            id: key,
            name: displayName(for: key, usesCredits: usesCredits),
            used: isUnlimited ? nil : used,
            limit: isUnlimited ? nil : limit,
            percentage: usedPercentage,
            resetDate: resetDate,
            unit: usesCredits ? .credits : .requests,
            isUnlimited: isUnlimited,
            overage: isUnlimited ? nil : overage,
            // Every Copilot quota runs on the billing month; GitHub exposes no
            // shorter window.
            window: .monthly
        )
    }

    /// Uses GitHub's own terminology. Since the June 2026 billing change the
    /// premium quota is denominated in AI credits, so calling it "premium
    /// requests" under token billing would be wrong.
    static func displayName(for quotaID: String, usesCredits: Bool) -> String {
        switch quotaID {
        case "premium_interactions": usesCredits ? "AI credits" : "Premium requests"
        case "chat": "Chat"
        case "completions": "Code completions"
        default:
            quotaID.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func planDisplayName(_ raw: String) -> String {
        switch raw {
        case "business": "Copilot Business"
        case "enterprise": "Copilot Enterprise"
        case "individual": "Copilot Pro"
        case "individual_pro_plus", "pro_plus": "Copilot Pro+"
        case "free_limited_copilot", "limited": "Copilot Free"
        default: raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Prefers the explicit UTC timestamp, falling back to the date-only field
    /// which GitHub documents as resetting at 00:00:00 UTC.
    static func parseResetDate(_ response: CopilotUserResponse) -> Date? {
        if let utc = response.quotaResetDateUTC, let parsed = ISO8601Date.parse(utc) {
            return parsed
        }
        guard let plain = response.quotaResetDate else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = plain.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
