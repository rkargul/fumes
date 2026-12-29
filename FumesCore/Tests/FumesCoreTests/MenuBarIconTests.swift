import XCTest
@testable import FumesCore

final class MenuBarIconTests: XCTestCase {

    // MARK: - The type

    func testOffIsTheOnlyCaseWithoutASymbol() {
        for icon in MenuBarIcon.allCases {
            if icon == .off {
                XCTAssertNil(icon.symbolName)
            } else {
                XCTAssertNotNil(icon.symbolName, "\(icon.rawValue) must draw something")
            }
        }
    }

    func testEveryCaseHasAUniqueNameAndSymbol() {
        let names = MenuBarIcon.allCases.map(\.displayName)
        XCTAssertEqual(Set(names).count, names.count, "Two rows reading the same is a bug")

        let symbols = MenuBarIcon.allCases.compactMap(\.symbolName)
        XCTAssertEqual(Set(symbols).count, symbols.count)
    }

    /// Raw values are persisted, so renaming a case silently resets everybody who
    /// chose it. Pinned here so that has to be a deliberate decision.
    func testRawValuesArePinned() {
        XCTAssertEqual(
            MenuBarIcon.allCases.map(\.rawValue),
            ["off", "fuelpump", "flame", "smoke", "gauge", "bolt", "chart", "sparkles"]
        )
    }

    func testOffIsTheDefault() {
        XCTAssertEqual(Preferences.default.menuBarIcon, .off)
    }

    func testTheComputedAccessorRoundTripsThroughTheRawString() {
        var preferences = Preferences.default
        for icon in MenuBarIcon.allCases {
            preferences.menuBarIcon = icon
            XCTAssertEqual(preferences.menuBarIconRaw, icon.rawValue)
            XCTAssertEqual(preferences.menuBarIcon, icon)
        }
    }

    func testAnUnknownRawStringReadsAsOff() {
        var preferences = Preferences.default
        preferences.menuBarIconRaw = "not-a-case"
        XCTAssertEqual(preferences.menuBarIcon, .off)
    }

    // MARK: - Icon styling

    private func segments(
        _ entries: [(ProviderID, ProviderState)],
        thresholds: [Double] = ThresholdTracker.defaultThresholds,
        now: Date = Date()
    ) -> [UsageFormatting.MenuBarSegment] {
        let style = MenuBarStyle(windows: .headline, thresholds: thresholds)
        return UsageFormatting.menuBarRows(
            entries: entries.map { (id: $0.0, state: $0.1) }, style: style, now: now
        ).flatMap { $0 }
    }

    func testNothingShownIsUnknownAndNotStale() {
        let style = UsageFormatting.menuBarIconStyle(for: [])
        XCTAssertEqual(style.severity, .unknown)
        XCTAssertFalse(style.isStale, "There is no data to be out of date")
    }

    /// One glyph cannot carry a per-provider color, so it takes the worst
    /// severity shown. It can over-warn, never under-warn.
    func testTheWorstSeverityWins() {
        let style = UsageFormatting.menuBarIconStyle(for: segments([
            (.claude, .loaded(Fixtures.usage(percentages: [("s", 96)]))),
            (.githubCopilot, .loaded(Fixtures.usage(
                provider: .githubCopilot, percentages: [("p", 12)]
            )))
        ]))
        XCTAssertEqual(style.severity, .critical)
    }

    func testAllHealthyStaysHealthy() {
        let style = UsageFormatting.menuBarIconStyle(for: segments([
            (.claude, .loaded(Fixtures.usage(percentages: [("s", 12)]))),
            (.githubCopilot, .loaded(Fixtures.usage(
                provider: .githubCopilot, percentages: [("p", 20)]
            )))
        ]))
        XCTAssertEqual(style.severity, .healthy)
    }

    /// Dimming the app glyph while one provider is still reporting fresh numbers
    /// would call the whole item untrustworthy when it is not.
    func testTheGlyphDimsOnlyWhenEveryShownProviderIsStale() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        func usage(_ id: ProviderID, ageInSeconds: TimeInterval) -> ProviderUsage {
            ProviderUsage(
                providerID: id,
                limits: [UsageLimit(id: "w", name: "W", percentage: 40, unit: .percentage)],
                fetchedAt: now.addingTimeInterval(-ageInSeconds)
            )
        }

        let oneFresh = UsageFormatting.menuBarIconStyle(for: segments([
            (.codex, .loaded(usage(.codex, ageInSeconds: 3600))),
            (.githubCopilot, .loaded(usage(.githubCopilot, ageInSeconds: 0)))
        ], now: now))
        XCTAssertFalse(oneFresh.isStale)

        let allOld = UsageFormatting.menuBarIconStyle(for: segments([
            (.codex, .loaded(usage(.codex, ageInSeconds: 3600))),
            (.githubCopilot, .loaded(usage(.githubCopilot, ageInSeconds: 3600)))
        ], now: now))
        XCTAssertTrue(allOld.isStale)
    }

    /// The glyph follows the user's own thresholds, exactly as the numbers do.
    func testSeverityFollowsTheConfiguredThresholds() {
        let entries: [(ProviderID, ProviderState)] = [
            (.claude, .loaded(Fixtures.usage(percentages: [("s", 62)])))
        ]
        XCTAssertEqual(
            UsageFormatting.menuBarIconStyle(for: segments(entries, thresholds: [40, 60, 80])).severity,
            .warning
        )
        XCTAssertEqual(
            UsageFormatting.menuBarIconStyle(for: segments(entries, thresholds: [])).severity,
            .healthy,
            "No thresholds means no critical band, for the glyph as well as the numbers"
        )
    }
}
