import XCTest
@testable import FumesCore

/// Covers the three menu bar defects fixed alongside the preferences migration:
/// shared coloring across providers, unlimited colliding with no-quota, and
/// severity ignoring the user's own thresholds.
final class MenuBarSegmentTests: XCTestCase {

    private let defaultThresholds = ThresholdTracker.defaultThresholds

    private func segments(
        _ entries: [(id: ProviderID, state: ProviderState)],
        thresholds: [Double]? = nil,
        now: Date = Date()
    ) -> [UsageFormatting.MenuBarSegment] {
        UsageFormatting.headlineRow(
            entries: entries,
            showAbbreviations: true,
            showPercentages: true,
            thresholds: thresholds ?? defaultThresholds,
            now: now
        )
    }

    // MARK: - Per-provider coloring

    /// The bug: one worst-case severity was applied to the whole string, so a
    /// critical Claude rendered a perfectly healthy Copilot in red as well.
    func testACriticalProviderDoesNotMakeAHealthyOneCritical() {
        let result = segments([
            (.claude, .loaded(Fixtures.usage(provider: .claude, percentages: [("session", 93)]))),
            (.githubCopilot, .loaded(Fixtures.usage(provider: .githubCopilot, percentages: [("premium", 21)])))
        ])

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].severity, .critical)
        XCTAssertEqual(result[1].severity, .healthy, "Copilot is fine and must render as fine")
    }

    /// Staleness is likewise per provider: one provider going quiet must not
    /// dim a provider that just updated.
    func testStalenessIsTrackedPerProvider() {
        let now = Date()
        let fresh = ProviderUsage(
            providerID: .githubCopilot,
            limits: [UsageLimit(id: "premium", name: "P", percentage: 20, unit: .credits)],
            fetchedAt: now
        )
        let old = ProviderUsage(
            providerID: .codex,
            limits: [UsageLimit(id: "session", name: "S", percentage: 40, unit: .percentage)],
            fetchedAt: now.addingTimeInterval(-3 * 3600)
        )

        let result = segments([(.codex, .loaded(old)), (.githubCopilot, .loaded(fresh))], now: now)
        XCTAssertTrue(result[0].isStale)
        XCTAssertFalse(result[1].isStale)
    }

    /// Joined on each segment's own leading separator, a row reads as the
    /// plain title: providers three spaces apart.
    func testSegmentsConcatenateBackIntoTheTitle() {
        let entries: [(id: ProviderID, state: ProviderState)] = [
            (.claude, .loaded(Fixtures.usage(provider: .claude, percentages: [("session", 55)]))),
            (.githubCopilot, .loaded(Fixtures.usage(provider: .githubCopilot, percentages: [("premium", 21)])))
        ]

        XCTAssertEqual(
            UsageFormatting.joinedTitle(segments(entries)),
            "\u{25CF} 55%   \u{25CF} 21%"
        )
    }

    /// Claude is exempt from aging, so a failed refresh is what dims it.
    func testClaudeIsDimmedWhenItsRefreshFailed() {
        let usage = Fixtures.usage(provider: .claude, percentages: [("session", 40)])
        XCTAssertFalse(segments([(.claude, .loaded(usage))])[0].isStale)

        let failed: [(id: ProviderID, state: ProviderState)] = [
            (.claude, .stale(usage, error: .claudeStatusLineReplaced))
        ]
        XCTAssertTrue(segments(failed)[0].isStale)
        XCTAssertTrue(
            UsageFormatting.accessibilityDescription(entries: failed, appName: "Fumes")
                .hasSuffix("Data may be out of date.")
        )
        XCTAssertTrue(segments([(.claude, .failed(.claudeSetupRequired))])[0].isStale)
    }

    func testNoConnectedProvidersYieldsNoSegments() {
        XCTAssertTrue(segments([]).isEmpty)
    }

    // MARK: - Unlimited is not the same as no quota

    /// Opposite meanings: unlimited cannot run out, no quota means we do not
    /// know. Both used to render as the same en dash.
    func testUnlimitedAndNoQuotaRenderDifferently() {
        let unlimited = ProviderUsage(
            providerID: .githubCopilot,
            limits: [
                UsageLimit(id: "chat", name: "Chat", unit: .credits, isUnlimited: true),
                UsageLimit(id: "completions", name: "Completions", unit: .credits, isUnlimited: true)
            ],
            fetchedAt: Date()
        )
        let noQuota = ProviderUsage(
            providerID: .githubCopilot,
            limits: [UsageLimit(id: "premium", name: "Premium", unit: .requests)],
            fetchedAt: Date()
        )

        let unlimitedText = UsageFormatting.menuBarFragment(
            for: .loaded(unlimited), provider: .githubCopilot,
            showAbbreviation: true, showPercentage: true
        )
        let noQuotaText = UsageFormatting.menuBarFragment(
            for: .loaded(noQuota), provider: .githubCopilot,
            showAbbreviation: true, showPercentage: true
        )

        XCTAssertEqual(unlimitedText, "\u{25CF} \u{221E}")
        XCTAssertEqual(noQuotaText, "\u{25CF} \u{2013}")
        XCTAssertNotEqual(unlimitedText, noQuotaText)
    }

    func testIsEntirelyUnlimitedNeedsEveryLimitUnlimited() {
        let mixed = ProviderUsage(
            providerID: .githubCopilot,
            limits: [
                UsageLimit(id: "chat", name: "Chat", unit: .credits, isUnlimited: true),
                UsageLimit(id: "premium", name: "Premium", percentage: 21, unit: .credits)
            ],
            fetchedAt: Date()
        )
        XCTAssertFalse(mixed.isEntirelyUnlimited, "A metered quota still needs reporting")

        let empty = ProviderUsage(providerID: .claude, limits: [], fetchedAt: Date())
        XCTAssertFalse(empty.isEntirelyUnlimited, "No limits is not the same as unlimited")
    }

    /// The user's real Copilot account: metered premium credits alongside
    /// unlimited chat and completions. The metered one must win the headline.
    func testMixedAccountStillShowsTheMeteredNumber() {
        let usage = ProviderUsage(
            providerID: .githubCopilot,
            limits: [
                UsageLimit(id: "premium", name: "AI credits", percentage: 21.2, unit: .credits),
                UsageLimit(id: "chat", name: "Chat", unit: .credits, isUnlimited: true)
            ],
            fetchedAt: Date()
        )
        XCTAssertEqual(usage.headlineLimit?.id, "premium")
        XCTAssertEqual(
            UsageFormatting.menuBarFragment(
                for: .loaded(usage), provider: .githubCopilot,
                showAbbreviation: true, showPercentage: true
            ),
            "\u{25CF} 21%"
        )
    }

    // MARK: - Severity follows the user's thresholds

    func testSeverityUsesTheHighestTwoConfiguredThresholds() {
        let limit = UsageLimit(id: "s", name: "S", percentage: 78, unit: .percentage)

        XCTAssertEqual(limit.severity(thresholds: [50, 75, 90]), .warning)
        XCTAssertEqual(limit.severity(thresholds: [50, 80, 95]), .healthy,
                       "78 is below a warning band that starts at 80")
        XCTAssertEqual(limit.severity(thresholds: [50, 60, 70]), .critical,
                       "78 is past a critical band that starts at 70")
    }

    /// The inconsistency this fixes: notifications used the editable preference
    /// while the menu bar hardcoded 75 and 90.
    func testMenuBarSeverityMatchesTheThresholdThatWouldNotify() {
        let usage = Fixtures.usage(percentages: [("session", 62)])
        let custom: [Double] = [40, 60, 80]

        let result = segments([(.claude, .loaded(usage))], thresholds: custom)
        XCTAssertEqual(result[0].severity, .warning,
                       "A 60% threshold that notifies must also color the menu bar")

        var tracker = ThresholdTracker()
        XCTAssertFalse(tracker.evaluate(usage, thresholds: custom).isEmpty,
                       "Same value, same thresholds: the notification does fire")
    }

    func testDefaultThresholdsPreserveTheOldBands() {
        func severity(_ percent: Double) -> UsageSeverity {
            UsageLimit(id: "s", name: "S", percentage: percent, unit: .percentage)
                .severity(thresholds: ThresholdTracker.defaultThresholds)
        }
        XCTAssertEqual(severity(74), .healthy)
        XCTAssertEqual(severity(75), .warning)
        XCTAssertEqual(severity(89), .warning)
        XCTAssertEqual(severity(90), .critical)
    }

    func testDegenerateThresholdListsDoNotCrash() {
        let limit = UsageLimit(id: "s", name: "S", percentage: 95, unit: .percentage)
        XCTAssertEqual(limit.severity(thresholds: []), .healthy)
        XCTAssertEqual(limit.severity(thresholds: [90]), .critical)
        XCTAssertEqual(limit.severity(thresholds: [.nan, 90]), .critical)
    }

    // MARK: - Emphasis

    /// Critical is the only state that earns color, so the menu bar stays calm
    /// while you work. The controller is left mapping two roles to two colors.
    func testOnlyCriticalEarnsEmphasis() {
        func emphasis(_ percentage: Double) -> UsageFormatting.MenuBarEmphasis {
            let usage = Fixtures.usage(percentages: [("session", percentage)])
            return UsageFormatting.headlineRow(
                entries: [(.claude, .loaded(usage))],
                showAbbreviations: true,
                showPercentages: true,
                thresholds: [50, 75, 90]
            )[0].emphasis
        }

        XCTAssertEqual(emphasis(10), .normal)
        XCTAssertEqual(emphasis(80), .normal, "Warning is not worth coloring the menu bar")
        XCTAssertEqual(emphasis(95), .critical)
    }

    // MARK: - Accessibility

    func testAccessibilityDescriptionNamesEachProviderAndItsHeadline() {
        let description = UsageFormatting.accessibilityDescription(
            entries: [
                (.claude, .loaded(Fixtures.usage(percentages: [("session", 42)]))),
                (.githubCopilot, .notConnected)
            ],
            appName: "Fumes"
        )

        XCTAssertEqual(
            description,
            "Fumes. Claude: 42% used. GitHub Copilot: no data"
        )
    }

    func testAccessibilityDescriptionSaysWhenNothingIsConnected() {
        XCTAssertEqual(
            UsageFormatting.accessibilityDescription(entries: [], appName: "Fumes"),
            "Fumes. No providers connected."
        )
    }

    /// Switching every provider off in the menu bar doesn't disconnect them.
    func testAccessibilityDescriptionSaysWhenEveryProviderIsHidden() {
        XCTAssertEqual(
            UsageFormatting.accessibilityDescription(entries: [], appName: "Fumes", isConnected: true),
            "Fumes. No providers shown in the menu bar."
        )
    }

    /// Aging is a function of elapsed time, not of the last refresh failing, so
    /// it is judged from the timestamps rather than from the states.
    func testAccessibilityDescriptionCallsOutAgingData() {
        let now = Date()
        let old = ProviderUsage(
            providerID: .codex,
            limits: [UsageLimit(id: "session", name: "Session", percentage: 42, unit: .percentage)],
            fetchedAt: now.addingTimeInterval(-3600)
        )

        let description = UsageFormatting.accessibilityDescription(
            entries: [(.codex, .loaded(old))], appName: "Fumes", now: now
        )
        XCTAssertTrue(description.hasSuffix("Data may be out of date."), description)
    }

    /// The menu bar shows no figure then either.
    func testAccessibilityDescriptionDoesNotReadOutAFigureFromBeforeTheReset() {
        let now = Date()
        let usage = Fixtures.usage(
            provider: .codex, percentages: [("session", 95)], resetDate: now.addingTimeInterval(-60)
        )
        XCTAssertEqual(
            UsageFormatting.accessibilityDescription(entries: [(.codex, .loaded(usage))], appName: "Fumes", now: now),
            "Fumes. Codex: has reset, waiting for new figures"
        )
    }

    func testAccessibilityDescriptionReportsAnError() {
        let description = UsageFormatting.accessibilityDescription(
            entries: [(.claude, .failed(.unauthorized))], appName: "Fumes"
        )
        XCTAssertEqual(description, "Fumes. Claude: Access was refused.")
    }
}
