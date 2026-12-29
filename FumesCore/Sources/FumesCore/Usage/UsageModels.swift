import Foundation

/// Stable identifier for a provider. Raw values are persisted in the cache and
/// history, so they must not change once shipped.
public enum ProviderID: String, Codable, Sendable, CaseIterable {
    case claude
    case githubCopilot = "github_copilot"
    case codex

    /// Mark drawn before a provider's figure in the menu bar.
    ///
    /// A placeholder the app replaces with the provider's tinted logo; the core
    /// draws nothing, so it only reserves the one character the logo occupies.
    /// Initials were tried first: "C" and "CP" cost as much width as a digit
    /// each and told you nothing the color did not.
    public var menuBarMark: String { "\u{25CF}" }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .githubCopilot: "GitHub Copilot"
        case .codex: "Codex"
        }
    }

    /// True when the age of this provider's data says nothing about whether it
    /// is still true.
    ///
    /// Claude's figures arrive only while Claude Code is in use, so an hour-old
    /// reading after an hour away is exactly as valid as it was. Dimming it
    /// because it is older than a few refresh intervals would be wrong; its
    /// validity is decided by `resets_at`, and its age is shown as text.
    public var ageReflectsActivity: Bool { self == .claude }

    /// False for a provider read from a local file, which being offline cannot
    /// break.
    public var needsNetwork: Bool { self != .claude }

    /// The name where `displayName` does not fit, such as a popover tab a third
    /// of 320 points wide. "GitHub Copilot" does not; "Copilot" says the same.
    public var shortName: String {
        switch self {
        case .claude: "Claude"
        case .githubCopilot: "Copilot"
        case .codex: "Codex"
        }
    }
}

/// The unit a quota is actually measured in.
///
/// This exists so the UI can never imply a precision the provider did not give
/// us. A subscription plan that reports "68% of your session window" must not
/// be rendered as a token count.
public enum UsageUnit: String, Codable, Sendable {
    case percentage
    case tokens
    case requests
    case credits
    case currency

    /// Label for a bare count, singular/plural handled by the caller.
    public var noun: String {
        switch self {
        case .percentage: "percent"
        case .tokens: "tokens"
        case .requests: "requests"
        case .credits: "credits"
        case .currency: ""
        }
    }
}

/// How long a quota window covers, when the provider says so.
///
/// Exists so the menu bar can put a short window and a long one on separate
/// lines without guessing from a quota's identifier. Providers set it while
/// mapping their own payloads, because only they know what their windows mean;
/// nil stays nil rather than being guessed at.
public enum UsageWindow: String, Codable, Sendable {
    /// Hours. Claude's five hour session window.
    case session
    /// Seven days. Claude's weekly windows, one per model family.
    case weekly
    /// A billing month. Copilot's quotas and Claude's extra usage.
    case monthly
}

/// One quota window, normalized across providers.
///
/// `used`, `limit` and `percentage` are all optional on purpose. Providers
/// differ in what they expose, and a missing value must stay missing rather
/// than being defaulted to zero, which would read as "you have used nothing".
public struct UsageLimit: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let used: Double?
    public let limit: Double?
    public let percentage: Double?
    public let resetDate: Date?
    public let unit: UsageUnit
    /// True when the provider says this quota has no ceiling.
    public let isUnlimited: Bool

    /// The cadence this window covers, when the provider makes it knowable.
    /// Nil for a window whose length we cannot honestly name.
    public let window: UsageWindow?

    /// The window's exact length in seconds, when the provider states it.
    public let windowLength: TimeInterval?

    /// Whether the provider marks this as the window currently governing the
    /// account. Nil when the provider does not say, which is every provider
    /// except Claude's curated list.
    ///
    /// The exact meaning is inferred from captured payloads rather than
    /// documented, so it only breaks ties in `headlineLimit`. It is not trusted
    /// far enough to override a higher percentage.
    public let isActive: Bool?

    /// How far past the ceiling this window has gone, in `unit`, on a plan that
    /// permits overage. Nil when there is none, or the provider does not report
    /// it.
    ///
    /// Kept separate from `percentage`, which stays clamped so the progress bar
    /// remains meaningful. Without this an account paying for overage read as a
    /// flat "100% used, 0% remaining", with nothing to say money was being spent.
    public let overage: Double?

    /// True for a figure the popover lists but the menu bar and notifications
    /// leave alone, such as Claude's extra usage.
    ///
    /// Extra usage is a spending cap the user opted into, not a quota that stops
    /// their work, so leading the menu bar with it, or notifying at 90% of it,
    /// misreads it as the window closest to running out. An explicit flag set by
    /// the provider mapping, rather than a check on the id, so no other code has
    /// to know any provider's vocabulary.
    public let isSupplementary: Bool

    public init(
        id: String,
        name: String,
        used: Double? = nil,
        limit: Double? = nil,
        percentage: Double? = nil,
        resetDate: Date? = nil,
        unit: UsageUnit,
        isUnlimited: Bool = false,
        isActive: Bool? = nil,
        overage: Double? = nil,
        window: UsageWindow? = nil,
        windowLength: TimeInterval? = nil,
        isSupplementary: Bool = false
    ) {
        self.id = id
        self.name = name
        self.used = used
        self.limit = limit
        self.unit = unit
        self.isUnlimited = isUnlimited
        self.resetDate = resetDate
        self.isActive = isActive
        self.overage = overage
        self.window = window
        self.windowLength = windowLength
        self.isSupplementary = isSupplementary
        self.percentage = Self.resolvePercentage(
            explicit: percentage, used: used, limit: limit, isUnlimited: isUnlimited
        )
    }

    /// Decodes field by field, defaulting anything absent.
    ///
    /// These values are persisted in the usage cache, and `UsageCache` decodes
    /// the whole file with `try?`, so the synthesised initializer meant that
    /// adding a single field silently discarded every cached value on the first
    /// launch after an update. Same reasoning, and the same shape, as
    /// `Preferences.init(from:)`.
    ///
    /// `id` is the one required field: an entry without it identifies nothing.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? id
        used = try? container.decodeIfPresent(Double.self, forKey: .used)
        limit = try? container.decodeIfPresent(Double.self, forKey: .limit)
        percentage = try? container.decodeIfPresent(Double.self, forKey: .percentage)
        resetDate = try? container.decodeIfPresent(Date.self, forKey: .resetDate)
        unit = (try? container.decodeIfPresent(UsageUnit.self, forKey: .unit)) ?? .percentage
        isUnlimited = (try? container.decodeIfPresent(Bool.self, forKey: .isUnlimited)) ?? false
        isActive = try? container.decodeIfPresent(Bool.self, forKey: .isActive)
        overage = try? container.decodeIfPresent(Double.self, forKey: .overage)
        window = try? container.decodeIfPresent(UsageWindow.self, forKey: .window)
        windowLength = try? container.decodeIfPresent(TimeInterval.self, forKey: .windowLength)
        isSupplementary = (try? container.decodeIfPresent(Bool.self, forKey: .isSupplementary)) ?? false
    }

    /// Prefers a provider supplied percentage, and only derives one when the
    /// provider gave both halves of the fraction. Never guesses a denominator.
    private static func resolvePercentage(
        explicit: Double?, used: Double?, limit: Double?, isUnlimited: Bool
    ) -> Double? {
        if isUnlimited { return nil }
        if let explicit, explicit.isFinite {
            return min(max(explicit, 0), 100)
        }
        guard let used, let limit, limit > 0, used.isFinite, limit.isFinite else { return nil }
        return min(max(used / limit * 100, 0), 100)
    }

    /// Severity band, used for both the menu bar state and notifications.
    ///
    /// Prefer `severity(thresholds:)` so the bands follow the user's configured
    /// notification thresholds. These defaults exist only for call sites with no
    /// access to preferences.
    ///
    /// Judged on `displayedPercentage`, not the raw value, so the color always
    /// agrees with the number beside it: 89.6% reads "90%" and is critical.
    public func severity(warning: Double = 75, critical: Double = 90) -> UsageSeverity {
        guard let displayed = displayedPercentage.map(Double.init) else { return .unknown }
        if displayed >= critical { return .critical }
        if displayed >= warning { return .warning }
        return .healthy
    }

    /// Severity derived from the same thresholds that drive notifications.
    ///
    /// Previously the menu bar hardcoded 75 and 90 while notifications used the
    /// editable preference, so moving your thresholds produced an alert at 60%
    /// while the menu bar still read healthy at 74%.
    ///
    /// The highest configured threshold is critical and the one below it is
    /// warning, which reproduces the old behavior for the default [50, 75, 90].
    public func severity(thresholds: [Double]) -> UsageSeverity {
        let sorted = thresholds.filter { $0.isFinite }.sorted()
        guard let critical = sorted.last else { return .healthy }
        let warning = sorted.count >= 2 ? sorted[sorted.count - 2] : critical
        return severity(warning: warning, critical: critical)
    }
}

public enum UsageSeverity: Int, Comparable, Sendable {
    case unknown = -1
    case healthy = 0
    case warning = 1
    case critical = 2

    public static func < (lhs: UsageSeverity, rhs: UsageSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Something about the account that is not a quota, such as Codex's credits
/// balance.
///
/// Kept out of `limits` because it has no percentage and no window: there it
/// would be a candidate for the menu bar and for threshold notifications.
public struct UsageDetail: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let value: String
    /// The soonest moment any part of what this describes runs out.
    public let expiresAt: Date?

    public init(id: String, label: String, value: String, expiresAt: Date? = nil) {
        self.id = id
        self.label = label
        self.value = value
        self.expiresAt = expiresAt
    }
}

/// A successful read from a provider.
public struct ProviderUsage: Codable, Sendable, Equatable {
    public let providerID: ProviderID
    public let limits: [UsageLimit]
    /// When this data was actually retrieved from the provider.
    public let fetchedAt: Date
    /// Plan name as the provider describes it, when exposed. Never inferred.
    public let planName: String?
    /// Set when the provider succeeded but cannot report quota for this
    /// account, for example an organization managed Copilot license.
    public let unavailableReason: String?
    /// Account facts that are not quotas, such as a credits balance.
    public let details: [UsageDetail]

    public init(
        providerID: ProviderID,
        limits: [UsageLimit],
        fetchedAt: Date,
        planName: String? = nil,
        unavailableReason: String? = nil,
        details: [UsageDetail] = []
    ) {
        self.providerID = providerID
        self.limits = limits
        self.fetchedAt = fetchedAt
        self.planName = planName
        self.unavailableReason = unavailableReason
        self.details = details
    }

    /// Tolerates fields added after a value was cached, for the same reason as
    /// `UsageLimit.init(from:)`: one new key must not discard the whole cache.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providerID = try container.decode(ProviderID.self, forKey: .providerID)
        limits = try container.decode([UsageLimit].self, forKey: .limits)
        fetchedAt = try container.decode(Date.self, forKey: .fetchedAt)
        planName = try? container.decodeIfPresent(String.self, forKey: .planName)
        unavailableReason = try? container.decodeIfPresent(String.self, forKey: .unavailableReason)
        details = (try? container.decodeIfPresent([UsageDetail].self, forKey: .details)) ?? []
    }

    /// The window the menu bar should lead with: the one closest to running out.
    ///
    /// `isActive` breaks ties and nothing more. Claude marks one window active,
    /// but the meaning is inferred from captured payloads rather than documented,
    /// and in every sample seen so far the active window is also the highest, so
    /// letting it override a higher percentage would add risk without evidence.
    ///
    /// Supplementary limits never qualify, however full: see
    /// `UsageLimit.isSupplementary`.
    public var headlineLimit: UsageLimit? {
        limits
            .filter { $0.percentage != nil && !$0.isSupplementary }
            .max { lhs, rhs in
                let left = lhs.percentage ?? 0
                let right = rhs.percentage ?? 0
                if left != right { return left < right }
                // Equal percentages: the one the provider marks active sorts higher.
                return !(lhs.isActive ?? false) && (rhs.isActive ?? false)
            }
    }

    /// The short window the menu bar leads with, for example Claude's five hour
    /// session.
    ///
    /// Falls back to `headlineLimit` for a provider that reports no short
    /// window at all, such as Copilot, so the top line is never empty for a
    /// provider that is reporting perfectly good numbers.
    public var shortWindowLimit: UsageLimit? {
        limits.first {
            $0.window == .session && $0.percentage != nil && !$0.isSupplementary
        } ?? headlineLimit
    }

    /// The long window shown beneath the short one: the weekly quota closest to
    /// running out, or a monthly one when the provider has no weekly window.
    ///
    /// Nil when it would repeat the line above, since two identical rows say
    /// nothing the first one did not.
    public var longWindowLimit: UsageLimit? {
        let weekly = reporting(.weekly)
        let candidates = weekly.isEmpty ? reporting(.monthly) : weekly
        let worst = candidates.max { ($0.percentage ?? 0) < ($1.percentage ?? 0) }

        guard let worst, worst.id != shortWindowLimit?.id else { return nil }
        return worst
    }

    private func reporting(_ window: UsageWindow) -> [UsageLimit] {
        limits.filter { $0.window == window && $0.percentage != nil && !$0.isSupplementary }
    }

    /// True when the provider reported quotas and every one of them is unlimited.
    ///
    /// Needed because unlimited limits carry no percentage and are therefore
    /// filtered out of `headlineLimit`, which previously made an unlimited plan
    /// indistinguishable from an account that reports no quota at all. They mean
    /// opposite things and must not render the same.
    public var isEntirelyUnlimited: Bool {
        !limits.isEmpty && limits.allSatisfy { $0.isUnlimited }
    }
}

/// What the UI renders for a provider at any moment.
///
/// `.stale` carries the last good payload so that a network failure degrades
/// into slightly old numbers rather than an empty box.
public enum ProviderState: Sendable, Equatable {
    case notConnected
    case connecting
    case loading(previous: ProviderUsage?)
    case loaded(ProviderUsage)
    case stale(ProviderUsage, error: ProviderError)
    /// No usable data at all. A provider that has succeeded before degrades to
    /// `.stale` instead, which keeps the numbers, so this case never has a last
    /// success to report.
    case failed(ProviderError)

    public var usage: ProviderUsage? {
        switch self {
        case .loaded(let u), .stale(let u, _): u
        case .loading(let previous): previous
        case .notConnected, .connecting, .failed: nil
        }
    }

    public var error: ProviderError? {
        switch self {
        case .stale(_, let e), .failed(let e): e
        default: nil
        }
    }

    public var isConnected: Bool {
        if case .notConnected = self { return false }
        return true
    }
}
