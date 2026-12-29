import XCTest
@testable import FumesCore

/// Covers which windows the menu bar reports and how it arranges them: a five
/// hour session and a weekly quota both readable without opening the popover,
/// stacked or side by side, and either one on its own.
final class MenuBarRowTests: XCTestCase {

    private let thresholds = ThresholdTracker.defaultThresholds

    /// Defaults to both windows, stacked, which is what ships.
    private func style(
        layout: MenuBarLayout = .twoLines,
        windows: MenuBarWindows = .both,
        value: UsageValue = .used,
        showProviderDots: Bool = true,
        showResetCountdown: Bool = false
    ) -> MenuBarStyle {
        MenuBarStyle(
            showProviderDots: showProviderDots,
            showPercentages: true,
            showResetCountdown: showResetCountdown,
            layout: layout,
            windows: windows,
            value: value,
            thresholds: thresholds
        )
    }

    private func rows(
        _ entries: [(id: ProviderID, state: ProviderState)],
        style: MenuBarStyle? = nil,
        now: Date = Date()
    ) -> [[UsageFormatting.MenuBarSegment]] {
        UsageFormatting.menuBarRows(
            entries: entries, style: style ?? self.style(), now: now
        )
    }

    private var claudeUsage: ProviderUsage {
        Fixtures.windowedUsage(windows: [
            ("session", .session, 32),
            ("weekly_all", .weekly, 61),
            ("weekly_opus", .weekly, 12)
        ])
    }

    // MARK: - Row selection

    func testSessionSitsAboveTheWorstWeeklyWindow() {
        let result = rows([(.claude, .loaded(claudeUsage))])

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].map(\.text), ["\u{25CF} 32%"])
        XCTAssertEqual(
            result[1].map(\.text), ["\u{25CF} 61%"],
            "The weekly window closest to running out is the one worth the second line"
        )
    }

    /// The whole point of the second line: the session figure must stay on top
    /// even when the weekly window is the higher of the two, which is exactly
    /// when a single headline row would have hidden the session.
    func testTheTopRowIsTheSessionEvenWhenTheWeeklyIsHigher() {
        let result = rows([(.claude, .loaded(claudeUsage))])
        XCTAssertEqual(result[0][0].text, "\u{25CF} 32%")

        let single = rows([(.claude, .loaded(claudeUsage))], style: style(windows: .headline))
        XCTAssertEqual(single.count, 1)
        XCTAssertEqual(
            single[0][0].text, "\u{25CF} 61%",
            "One window still leads with whatever is worst"
        )
    }

    func testASingleWindowKeepsTheLongStandingSingleRow() {
        let result = rows([(.claude, .loaded(claudeUsage))], style: style(windows: .headline))

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(
            result[0].map(\.text),
            UsageFormatting.headlineRow(
                entries: [(.claude, .loaded(claudeUsage))],
                showAbbreviations: true,
                showPercentages: true,
                thresholds: thresholds
            ).map(\.text)
        )
    }

    func testEachSingleWindowChoiceIsReported() {
        let entries: [(id: ProviderID, state: ProviderState)] = [(.claude, .loaded(claudeUsage))]

        func text(_ windows: MenuBarWindows) -> String {
            rows(entries, style: style(windows: windows))[0][0].text
        }

        XCTAssertEqual(text(.headline), "\u{25CF} 61%")
        XCTAssertEqual(text(.short), "\u{25CF} 32%")
        XCTAssertEqual(text(.long), "\u{25CF} 61%")
    }

    /// The whole point of splitting the two controls apart: asking for one
    /// window gets one line whatever the arrangement is set to, where it used to
    /// be silently overridden into a stacked pair.
    func testASingleWindowIgnoresTheArrangement() {
        let entries: [(id: ProviderID, state: ProviderState)] = [(.claude, .loaded(claudeUsage))]

        for windows in MenuBarWindows.allCases where windows != .both {
            for layout in MenuBarLayout.allCases {
                let result = rows(entries, style: style(layout: layout, windows: windows))
                XCTAssertEqual(
                    result.count, 1,
                    "\(windows.rawValue) names one window, so \(layout.rawValue) has nothing to arrange"
                )
            }
        }
    }

    /// Stacked, the short window is always above the long one, or the two lines
    /// would stop meaning the same thing in the same place.
    func testStackedAlwaysPutsTheShortWindowOnTop() {
        let result = rows(
            [(.claude, .loaded(claudeUsage))], style: style(layout: .twoLines, windows: .both)
        )
        XCTAssertEqual(result.map { $0[0].text }, ["\u{25CF} 32%", "\u{25CF} 61%"])
    }

    // MARK: - Side by side

    /// Both windows on one line: one mark, then the session, then the weekly.
    func testSideBySidePairsBothWindowsUnderOneMark() {
        let result = rows(
            [(.claude, .loaded(claudeUsage))], style: style(layout: .oneLine, windows: .both)
        )

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].map(\.text), ["\u{25CF} 32%", "61%"])
        XCTAssertEqual(result[0].map(\.lead), [.none, .sibling])
        XCTAssertEqual(
            result[0].map(\.markLength), [2, 0],
            "The pair shares a mark, so only the first segment carries one"
        )
    }

    /// A narrow gap inside a provider's pair and a wide one between providers is
    /// the only thing keeping four figures from reading as four providers.
    func testSideBySideSeparatesPairsMoreWidelyThanTheirFigures() {
        let copilot = Fixtures.windowedUsage(
            provider: .githubCopilot,
            windows: [("premium_interactions", .monthly, 40)]
        )

        let result = rows(
            [(.claude, .loaded(claudeUsage)), (.githubCopilot, .loaded(copilot))],
            style: style(layout: .oneLine, windows: .both)
        )

        XCTAssertEqual(result[0].map(\.lead), [.none, .sibling, .provider])
        XCTAssertEqual(
            result[0].map(\.leadingSeparator),
            ["", UsageFormatting.windowSeparator, UsageFormatting.separator]
        )
    }

    /// Each figure is colored from its own window, which is what two segments
    /// buy over one merged string.
    func testSideBySideColorsEachFigureFromItsOwnWindow() {
        let usage = Fixtures.windowedUsage(windows: [
            ("session", .session, 12),
            ("weekly_all", .weekly, 95)
        ])

        let result = rows(
            [(.claude, .loaded(usage))], style: style(layout: .oneLine, windows: .both)
        )

        XCTAssertEqual(result[0].map(\.emphasis), [.normal, .critical])
    }

    /// A provider with only one window contributes one figure, not a figure and
    /// a placeholder.
    func testSideBySideGivesAProviderWithOneWindowOneFigure() {
        let copilot = Fixtures.windowedUsage(
            provider: .githubCopilot,
            windows: [("premium_interactions", .monthly, 40)]
        )

        let result = rows(
            [(.githubCopilot, .loaded(copilot))], style: style(layout: .oneLine, windows: .both)
        )

        XCTAssertEqual(result[0].map(\.text), ["\u{25CF} 40%"])
    }

    // MARK: - Used or remaining

    func testRemainingCountsDownFromWhatIsLeft() {
        let result = rows(
            [(.claude, .loaded(claudeUsage))], style: style(value: .remaining)
        )

        XCTAssertEqual(result[0][0].text, "\u{25CF} 68%")
        XCTAssertEqual(result[1][0].text, "\u{25CF} 39%")
    }

    /// Severity is judged on what has been spent whichever way the figure is
    /// written, so a menu bar counting down from 100 still turns red on the way
    /// out.
    func testRemainingStillGoesCriticalOnHighUsage() {
        let usage = Fixtures.windowedUsage(windows: [
            ("session", .session, 12),
            ("weekly_all", .weekly, 95)
        ])

        let result = rows([(.claude, .loaded(usage))], style: style(value: .remaining))

        XCTAssertEqual(result[1][0].text, "\u{25CF} 5%")
        XCTAssertEqual(result[1][0].emphasis, .critical)
        XCTAssertEqual(result[0][0].emphasis, .normal)
    }

    // MARK: - Style from preferences

    /// The settings screen writes preferences and the menu bar reads a style,
    /// so the translation between them is worth pinning down.
    func testStyleIsBuiltFromPreferences() {
        var preferences = Preferences.default
        preferences.showProviderDots = false
        preferences.showPercentages = false
        preferences.showResetCountdown = true
        preferences.menuBarLayout = .oneLine
        preferences.menuBarWindow = .short
        preferences.menuBarValue = .remaining
        preferences.thresholds = [80]

        let style = MenuBarStyle(preferences: preferences)

        XCTAssertFalse(style.showProviderDots)
        XCTAssertFalse(style.showPercentages)
        XCTAssertTrue(style.showResetCountdown)
        XCTAssertEqual(style.layout, .oneLine)
        XCTAssertEqual(style.windows, .short)
        XCTAssertEqual(style.value, .remaining)
        XCTAssertEqual(style.thresholds, [80])
    }

    /// Switching the preference on must not add a blank line under an account
    /// that has only one window to report.
    func testAProviderWithNoLongWindowStaysOnOneRow() {
        let copilot = Fixtures.windowedUsage(
            provider: .githubCopilot,
            windows: [("premium_interactions", .monthly, 40)]
        )

        let result = rows([(.githubCopilot, .loaded(copilot))])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].map(\.text), ["\u{25CF} 40%"])
    }

    /// Cached limits written before windows existed carry no cadence, so the
    /// menu bar falls back to one line rather than inventing a second.
    func testLimitsWithoutADeclaredWindowStayOnOneRow() {
        let legacy = Fixtures.usage(percentages: [("session", 32), ("weekly_all", 61)])
        XCTAssertEqual(rows([(.claude, .loaded(legacy))]).count, 1)
    }

    /// A provider with nothing for the bottom row keeps its place on the top
    /// one rather than being given a placeholder for a quota it does not have.
    func testProvidersWithoutALongWindowAreAbsentOnlyFromTheSecondRow() {
        let copilot = Fixtures.windowedUsage(
            provider: .githubCopilot,
            windows: [("premium_interactions", .monthly, 40)]
        )

        let result = rows([
            (.claude, .loaded(claudeUsage)),
            (.githubCopilot, .loaded(copilot))
        ])

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].map(\.providerID), [.claude, .githubCopilot])
        XCTAssertEqual(result[1].map(\.providerID), [.claude])
    }

    func testNoConnectedProvidersYieldsNoRows() {
        XCTAssertTrue(rows([]).isEmpty)
    }

    // MARK: - Styling

    /// Each row is colored from the window it is actually showing. A critical
    /// weekly figure must not paint a healthy session line red above it.
    func testEachRowIsColoredFromItsOwnWindow() {
        let usage = Fixtures.windowedUsage(windows: [
            ("session", .session, 12),
            ("weekly_all", .weekly, 95)
        ])

        let result = rows([(.claude, .loaded(usage))])
        XCTAssertEqual(result[0][0].emphasis, .normal)
        XCTAssertEqual(result[1][0].emphasis, .critical)
    }

    /// The countdown belongs to the window on that line, not to the headline.
    func testEachRowCountsDownItsOwnReset() {
        let now = Date()
        let usage = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(
                    id: "session", name: "session", percentage: 32,
                    resetDate: now.addingTimeInterval(2 * 3600), unit: .percentage, window: .session
                ),
                UsageLimit(
                    id: "weekly_all", name: "weekly", percentage: 61,
                    resetDate: now.addingTimeInterval(3 * 86400), unit: .percentage, window: .weekly
                )
            ],
            fetchedAt: now
        )

        let result = rows(
            [(.claude, .loaded(usage))], style: style(showResetCountdown: true), now: now
        )

        XCTAssertEqual(result[0][0].text, "\u{25CF} 32% \u{00B7} 2h")
        XCTAssertEqual(result[1][0].text, "\u{25CF} 61% \u{00B7} 3d")
    }

    /// Staleness is a property of the fetch, so it dims both of a provider's
    /// lines together.
    func testStalenessDimsBothRows() {
        let now = Date()
        let old = Fixtures.windowedUsage(
            provider: .codex,
            windows: [("session", .session, 32), ("weekly_all", .weekly, 61)],
            fetchedAt: now.addingTimeInterval(-3 * 3600)
        )

        let result = rows([(.codex, .loaded(old))], now: now)
        XCTAssertTrue(result[0][0].isStale)
        XCTAssertTrue(result[1][0].isStale)
    }

    /// The mark is tinted by provider and the figure by severity, so the length
    /// of the prefix has to be exact or the wrong characters get the wrong
    /// color.
    func testTheMarkLengthCoversTheDotAndItsSpace() {
        let entries: [(id: ProviderID, state: ProviderState)] = [(.claude, .loaded(claudeUsage))]

        let marked = rows(entries)[0][0]
        XCTAssertEqual(marked.markLength, 2)
        XCTAssertEqual(
            (marked.text as NSString).substring(to: marked.markLength),
            "\u{25CF} "
        )

        let bare = rows(entries, style: style(showProviderDots: false))
        XCTAssertEqual(bare[0][0].markLength, 0, "Nothing to tint when the dot is switched off")
        XCTAssertEqual(bare[0][0].text, "32%")
    }

    // MARK: - Accessibility

    /// VoiceOver reads both windows once both exist, since hearing the session
    /// alone is the thing the second line was added to stop.
    func testAccessibilityDescriptionNamesBothWindows() {
        let description = UsageFormatting.accessibilityDescription(
            entries: [(.claude, .loaded(claudeUsage))], appName: "Fumes"
        )

        XCTAssertEqual(
            description,
            "Fumes. Claude: session, 32% used. weekly_all, 61% used"
        )
    }
}
