import XCTest
@testable import FumesCore

/// The menu bar countdown to the next reset.
///
/// Exact by construction: the provider supplies the reset timestamp, so unlike
/// a burn-rate projection this can never be misleading. The only way to get it
/// wrong is to show it when there is nothing to count down to.
final class ResetCountdownTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Formatting

    func testMinutesUnderAnHour() {
        func countdown(_ seconds: TimeInterval) -> String? {
            UsageFormatting.compactResetCountdown(for: now.addingTimeInterval(seconds), now: now)
        }
        XCTAssertEqual(countdown(45 * 60), "45m")
        XCTAssertEqual(countdown(60), "1m")
        // Rounds up, so a countdown never reads 0m while time remains.
        XCTAssertEqual(countdown(30), "1m")
        XCTAssertEqual(countdown(1), "1m")
    }

    func testHoursAndMinutes() {
        func countdown(_ seconds: TimeInterval) -> String? {
            UsageFormatting.compactResetCountdown(for: now.addingTimeInterval(seconds), now: now)
        }
        XCTAssertEqual(countdown(2 * 3600 + 14 * 60), "2h14m")
        XCTAssertEqual(countdown(3 * 3600), "3h", "A whole hour drops the minutes")
        XCTAssertEqual(countdown(3600), "1h")
        XCTAssertEqual(countdown(23 * 3600 + 59 * 60), "23h59m")
    }

    /// Copilot's monthly window lives out here, where hours are noise.
    func testDaysBeyondTwentyFourHours() {
        func countdown(_ seconds: TimeInterval) -> String? {
            UsageFormatting.compactResetCountdown(for: now.addingTimeInterval(seconds), now: now)
        }
        XCTAssertEqual(countdown(86400), "1d")
        XCTAssertEqual(countdown(12 * 86400), "12d")
        XCTAssertEqual(countdown(16 * 86400 + 6 * 3600), "16d")
    }

    /// Whole minutes are rounded up once, before choosing a bucket, so the
    /// last minute before the hour reads "1h" rather than "60m", and the
    /// hours branch rounds the same way the minutes branch does.
    func testTheHourBoundaryNeverReads60m() {
        func countdown(_ seconds: TimeInterval) -> String? {
            UsageFormatting.compactResetCountdown(for: now.addingTimeInterval(seconds), now: now)
        }
        XCTAssertEqual(countdown(3540), "59m")
        XCTAssertEqual(countdown(3541), "1h")
        XCTAssertEqual(countdown(3599), "1h", "Was 60m")
        XCTAssertEqual(countdown(3600), "1h")
        XCTAssertEqual(countdown(3601), "1h1m", "Rounded up like the minutes branch")
        XCTAssertEqual(countdown(2 * 3600 + 14 * 60 + 30), "2h15m")
        XCTAssertEqual(countdown(86399), "1d", "The day boundary follows the same rule")

        for seconds in stride(from: 1.0, through: 3600, by: 1) {
            XCTAssertNotEqual(countdown(seconds), "60m", "at \(seconds)s")
        }
    }

    /// The popover's wording shares the same bucketing.
    func testPopoverDescriptionAgreesAtTheHourBoundary() {
        func describe(_ seconds: TimeInterval) -> String? {
            UsageFormatting.resetDescription(for: now.addingTimeInterval(seconds), now: now)
        }
        XCTAssertEqual(describe(3540), "Resets in 59m")
        XCTAssertEqual(describe(3599), "Resets in 1h")
        XCTAssertEqual(describe(3600), "Resets in 1h")
    }

    func testExpiredAndMissing() {
        XCTAssertEqual(
            UsageFormatting.compactResetCountdown(for: now.addingTimeInterval(-10), now: now),
            "now"
        )
        XCTAssertNil(UsageFormatting.compactResetCountdown(for: nil, now: now))
    }

    /// Narrow enough to be worth offering at all.
    func testStaysShortEnoughForAMenuBar() {
        let samples: [TimeInterval] = [59, 600, 3600, 3600 * 2 + 840, 86_400 * 16]
        for seconds in samples {
            let text = UsageFormatting.compactResetCountdown(
                for: now.addingTimeInterval(seconds), now: now
            )
            XCTAssertLessThanOrEqual(text?.count ?? 0, 6, "\(text ?? "nil") is too wide")
        }
    }

    // MARK: - Menu bar integration

    private func usage(
        percentage: Double = 55,
        resetIn seconds: TimeInterval? = 2 * 3600 + 14 * 60,
        provider: ProviderID = .claude
    ) -> ProviderUsage {
        ProviderUsage(
            providerID: provider,
            limits: [UsageLimit(
                id: "session", name: "5-hour session",
                percentage: percentage,
                resetDate: seconds.map { now.addingTimeInterval($0) },
                unit: .percentage
            )],
            fetchedAt: now
        )
    }

    private func fragment(
        _ state: ProviderState,
        countdown: Bool,
        provider: ProviderID = .claude
    ) -> String {
        UsageFormatting.menuBarFragment(
            for: state, provider: provider,
            showAbbreviation: true, showPercentage: true,
            showResetCountdown: countdown, now: now
        )
    }

    func testOffByDefaultLeavesTheLabelUnchanged() {
        XCTAssertEqual(fragment(.loaded(usage()), countdown: false), "\u{25CF} 55%")
        XCTAssertFalse(Preferences.default.showResetCountdown, "Width is opt in")
    }

    func testEnabledAppendsTheCountdown() {
        XCTAssertEqual(fragment(.loaded(usage()), countdown: true), "\u{25CF} 55% \u{00B7} 2h14m")
    }

    /// Stale data is still counting down to a real reset, so the countdown
    /// stays. The dimming already communicates that the number is old.
    func testStaleStateStillCountsDown() {
        let state = ProviderState.stale(usage(), error: .networkUnavailable)
        XCTAssertEqual(fragment(state, countdown: true), "\u{25CF} 55% \u{00B7} 2h14m")
    }

    func testLoadingKeepsThePreviousCountdown() {
        XCTAssertEqual(
            fragment(.loading(previous: usage()), countdown: true),
            "\u{25CF} 55% \u{00B7} 2h14m"
        )
    }

    // MARK: - States with nothing to count down to

    func testNoCountdownWhenThereIsNoResetDate() {
        XCTAssertEqual(fragment(.loaded(usage(resetIn: nil)), countdown: true), "\u{25CF} 55%")
    }

    func testNoCountdownOnErrorOrDisconnected() {
        XCTAssertEqual(fragment(.failed(.unavailable), countdown: true), "\u{25CF} \u{2014}")
        XCTAssertEqual(fragment(.notConnected, countdown: true), "\u{25CF} ?")
        XCTAssertEqual(fragment(.loading(previous: nil), countdown: true), "\u{25CF} …")
    }

    /// An unlimited quota is not counting down to anything, and neither is an
    /// account that reports no quota at all.
    func testNoCountdownForUnlimitedOrUnreportedQuotas() {
        let unlimited = ProviderUsage(
            providerID: .githubCopilot,
            limits: [UsageLimit(
                id: "chat", name: "Chat",
                resetDate: now.addingTimeInterval(3600),
                unit: .credits, isUnlimited: true
            )],
            fetchedAt: now
        )
        XCTAssertEqual(
            fragment(.loaded(unlimited), countdown: true, provider: .githubCopilot),
            "\u{25CF} \u{221E}"
        )

        let noQuota = ProviderUsage(
            providerID: .githubCopilot,
            limits: [UsageLimit(
                id: "premium", name: "Premium",
                resetDate: now.addingTimeInterval(3600), unit: .requests
            )],
            fetchedAt: now
        )
        XCTAssertEqual(
            fragment(.loaded(noQuota), countdown: true, provider: .githubCopilot),
            "\u{25CF} \u{2013}"
        )
    }

    /// The countdown belongs to the window actually being shown, which is the
    /// one closest to running out, not simply the first one.
    func testCountdownFollowsTheWindowOnDisplay() {
        let multi = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(id: "session", name: "5-hour session", percentage: 20,
                           resetDate: now.addingTimeInterval(600), unit: .percentage),
                UsageLimit(id: "weekly_all", name: "Weekly", percentage: 88,
                           resetDate: now.addingTimeInterval(3 * 86400), unit: .percentage)
            ],
            fetchedAt: now
        )
        XCTAssertEqual(
            fragment(.loaded(multi), countdown: true),
            "\u{25CF} 88% \u{00B7} 3d",
            "Weekly is the window at risk, so its reset is the one that matters"
        )
    }

    // MARK: - Wiring

    func testRowCarriesTheCountdown() {
        let entries: [(id: ProviderID, state: ProviderState)] = [
            (.claude, .loaded(usage())),
            (.githubCopilot, .loaded(usage(percentage: 21, resetIn: 16 * 86400, provider: .githubCopilot)))
        ]

        let title = UsageFormatting.joinedTitle(UsageFormatting.headlineRow(
            entries: entries, showResetCountdown: true, now: now
        ))
        XCTAssertEqual(title, "\u{25CF} 55% \u{00B7} 2h14m   \u{25CF} 21% \u{00B7} 16d")
    }

    /// The first new preference since the migration landed, so this doubles as
    /// proof that the migration does what it was built for.
    func testOldPreferencesBlobGainsTheFieldWithoutLosingAnything() throws {
        let v1 = """
        {
          "enabledProviders": ["claude"],
          "claudeRiskAcknowledged": true,
          "hasCompletedFirstRun": true,
          "showPercentages": true
        }
        """
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(v1.utf8))

        XCTAssertFalse(prefs.showResetCountdown, "Absent field takes its default")
        XCTAssertEqual(prefs.enabledProviders, [.claude], "And nothing else is lost")
        XCTAssertTrue(prefs.hasCompletedFirstRun)
    }
}
