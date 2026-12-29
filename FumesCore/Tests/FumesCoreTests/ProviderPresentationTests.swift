import XCTest
@testable import FumesCore

/// The popover's decision about what to render used to live in a `ViewBuilder`
/// switch, where nothing could reach it. It is also where the throttled-refresh
/// spinner bug surfaced, so this is where the regression belongs.
final class ProviderPresentationTests: XCTestCase {

    private func row(
        _ state: ProviderState,
        provider: ProviderID = .githubCopilot,
        now: Date = Date()
    ) -> ProviderPresentation.Row {
        ProviderPresentation.row(for: state, provider: provider, now: now)
    }

    private func usage(percentage: Double = 42, fetchedAt: Date = Date()) -> ProviderUsage {
        ProviderUsage(
            providerID: .githubCopilot,
            limits: [
                UsageLimit(id: "session", name: "5-hour session", percentage: percentage, unit: .percentage)
            ],
            fetchedAt: fetchedAt
        )
    }

    // MARK: - Failure states keep their message

    /// The bug this extraction exists to pin. A provider with no previous data
    /// must show the error and a way to act on it, never a bare spinner.
    func testFailureOffersTheErrorAndARetry() {
        guard case .failure(let title, let message, let suggestion, let action) =
            row(.failed(.unavailable))
        else { return XCTFail("Expected a failure row") }

        XCTAssertEqual(title, "Unable to update GitHub Copilot")
        XCTAssertEqual(message, ProviderError.unavailable.userMessage)
        XCTAssertEqual(suggestion, ProviderError.unavailable.recoverySuggestion)
        XCTAssertEqual(action.title, "Retry")
        XCTAssertEqual(action.kind, .retry)
    }

    /// A provider that was never connected needs Settings, not a retry that will
    /// fail the same way.
    func testUnauthenticatedFailureOffersConnectInstead() {
        guard case .failure(_, _, _, let action) = row(.failed(.notAuthenticated))
        else { return XCTFail("Expected a failure row") }

        XCTAssertEqual(action.title, "Connect")
        XCTAssertEqual(action.kind, .connect)
    }

    func testNotConnectedOffersConnect() {
        guard case .message(let text, let action) = row(.notConnected)
        else { return XCTFail("Expected a message row") }

        XCTAssertEqual(text, "Not connected.")
        XCTAssertEqual(action?.kind, .connect)
    }

    // MARK: - Loading never discards numbers it already has

    func testLoadingWithFreshPreviousValuesIsNotMarkedStale() {
        guard case .limits(let limits, _, let isStale, let note, let action) =
            row(.loading(previous: usage()))
        else { return XCTFail("Expected limit rows") }

        XCTAssertEqual(limits.first?.percentage, 42)
        XCTAssertFalse(isStale, "A refresh in flight does not age fresh numbers")
        XCTAssertNil(note)
        XCTAssertNil(action)
    }

    func testLoadingWithOldPreviousValuesIsMarkedStale() {
        let old = usage(fetchedAt: Date().addingTimeInterval(-3600))
        guard case .limits(_, _, let isStale, let note, _) = row(.loading(previous: old))
        else { return XCTFail("Expected limit rows") }

        XCTAssertTrue(isStale)
        XCTAssertNotNil(note)
    }

    func testLoadingWithNothingYetShowsProgress() {
        XCTAssertEqual(row(.loading(previous: nil)), .working(text: "Loading…"))
        XCTAssertEqual(row(.connecting), .working(text: "Connecting…"))
    }

    // MARK: - Aging is judged from the timestamp

    /// A refresh that simply stops happening produces no error, so a `.loaded`
    /// state can still be showing numbers that are hours old.
    func testLoadedButAgedCarriesANote() {
        let now = Date()
        guard case .limits(_, _, let isStale, let note, let action) =
            row(.loaded(usage(fetchedAt: now.addingTimeInterval(-3600))), now: now)
        else { return XCTFail("Expected limit rows") }

        XCTAssertTrue(isStale)
        XCTAssertEqual(note, "Last updated 1 hour ago.")
        XCTAssertNil(action)
    }

    func testFreshlyLoadedCarriesNoNote() {
        let now = Date()
        guard case .limits(_, _, let isStale, let note, let action) =
            row(.loaded(usage(fetchedAt: now)), now: now)
        else { return XCTFail("Expected limit rows") }

        XCTAssertFalse(isStale)
        XCTAssertNil(note)
        XCTAssertNil(action)
    }

    func testStaleStateExplainsWhy() {
        guard case .limits(_, _, let isStale, let note, let action) =
            row(.stale(usage(), error: .networkUnavailable))
        else { return XCTFail("Expected limit rows") }

        XCTAssertTrue(isStale)
        XCTAssertEqual(note, ProviderError.networkUnavailable.userMessage + " Last updated just now.")
        XCTAssertEqual(action, .init(title: "Retry", kind: .retry))
    }

    /// An account whose license is managed elsewhere is a real state, not an
    /// error, and gets a sentence rather than a Retry button.
    func testAccountWithoutQuotaExplainsItselfWithNoAction() {
        let reported = ProviderUsage(
            providerID: .githubCopilot,
            limits: [],
            fetchedAt: Date(),
            unavailableReason: "GitHub did not report any quota for this account."
        )

        guard case .message(let text, let action) =
            row(.loaded(reported), provider: .githubCopilot)
        else { return XCTFail("Expected a message row") }

        XCTAssertEqual(text, "GitHub did not report any quota for this account.")
        XCTAssertNil(action, "There is nothing for the user to do about it")
    }

    // MARK: - Tabs

    private func tab(
        _ state: ProviderState,
        provider: ProviderID = .githubCopilot,
        value: UsageValue = .used,
        now: Date = Date()
    ) -> ProviderPresentation.Tab {
        ProviderPresentation.tab(
            for: state, provider: provider, now: now,
            thresholds: [50, 75, 90], value: value
        )
    }

    func testTabCarriesTheHeadlineFigureAndItsBand() {
        let result = tab(.loaded(usage(percentage: 92)))
        XCTAssertEqual(result.figure, .percentage(92))
        XCTAssertEqual(result.severity, .critical)
        XCTAssertNil(result.badge)
        XCTAssertEqual(result.accessibilityLabel, "GitHub Copilot, 92% used")
    }

    func testTabFollowsTheRemainingSetting() {
        let result = tab(.loaded(usage(percentage: 30)), value: .remaining)
        XCTAssertEqual(result.figure, .percentage(70))
        XCTAssertEqual(result.severity, .healthy, "Severity is judged on what was spent")
        XCTAssertEqual(result.accessibilityLabel, "GitHub Copilot, 70% remaining")
    }

    func testTabUsesTheSameRoundingAsEverySurface() {
        // 89.6 reads 90 and is critical, exactly as in the menu bar.
        let result = tab(.loaded(usage(percentage: 89.6)))
        XCTAssertEqual(result.figure, .percentage(90))
        XCTAssertEqual(result.severity, .critical)
    }

    func testAgedTabIsMarkedStale() {
        let now = Date()
        let result = tab(.loaded(usage(fetchedAt: now.addingTimeInterval(-3600))), now: now)
        XCTAssertEqual(result.badge, .stale)
        XCTAssertEqual(result.figure, .percentage(42), "Old numbers are still shown")
    }

    /// Being offline would otherwise light every tab red at once.
    func testRetryableErrorWithNumbersIsStaleNotAlarming() {
        let result = tab(.stale(usage(), error: .networkUnavailable))
        XCTAssertEqual(result.badge, .stale)
    }

    func testErrorNeedingTheUserAsksForAttention() {
        let result = tab(.stale(usage(), error: .keychainAuthorizationRequired))
        XCTAssertEqual(result.badge, .attention)
        XCTAssertTrue(result.accessibilityLabel.hasSuffix(", needs attention"))
    }

    func testFailedTabAsksForAttentionWithNoFigure() {
        let result = tab(.failed(.unavailable))
        XCTAssertEqual(result.badge, .attention)
        XCTAssertEqual(result.figure, .none)
        XCTAssertEqual(result.severity, .unknown)
    }

    func testNotConnectedTabAsksForAttention() {
        XCTAssertEqual(tab(.notConnected).badge, .attention)
    }

    func testTabIsPendingWhileNothingHasArrived() {
        XCTAssertEqual(tab(.connecting).figure, .pending)
        XCTAssertEqual(tab(.loading(previous: nil)).figure, .pending)
        XCTAssertNil(tab(.connecting).badge)
    }

    func testTabIsPendingOnceTheHeadlineWindowHasReset() {
        let now = Date()
        let reset = ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(
                id: "session", name: "5-hour session", percentage: 95,
                resetDate: now.addingTimeInterval(-60), unit: .percentage
            )],
            fetchedAt: now
        )
        let result = tab(.loaded(reset), now: now)
        XCTAssertEqual(result.figure, .pending)
        XCTAssertEqual(result.severity, .unknown, "An old alarming number is not shown")
    }

    func testEntirelyUnlimitedTab() {
        let unlimited = ProviderUsage(
            providerID: .githubCopilot,
            limits: [UsageLimit(id: "chat", name: "Chat", unit: .requests, isUnlimited: true)],
            fetchedAt: Date()
        )
        let result = tab(.loaded(unlimited), provider: .githubCopilot)
        XCTAssertEqual(result.figure, .unlimited)
        XCTAssertEqual(result.severity, .unknown)
        XCTAssertEqual(result.accessibilityLabel, "GitHub Copilot, unlimited")
    }

    func testSupplementaryLimitDoesNotDriveTheTab() {
        let withExtra = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(id: "session", name: "5-hour session", percentage: 10, unit: .percentage),
                UsageLimit(
                    id: "extra", name: "Extra usage", percentage: 100,
                    unit: .currency, isSupplementary: true
                ),
            ],
            fetchedAt: Date()
        )
        let result = tab(.loaded(withExtra))
        XCTAssertEqual(result.figure, .percentage(10))
        XCTAssertEqual(result.severity, .healthy)
    }

    func testAccountWithoutQuotaHasNoFigureAndNoBadge() {
        let none = ProviderUsage(
            providerID: .githubCopilot, limits: [], fetchedAt: Date(),
            unavailableReason: "GitHub did not report any quota for this account."
        )
        let result = tab(.loaded(none), provider: .githubCopilot)
        XCTAssertEqual(result.figure, .none)
        XCTAssertNil(result.badge)
    }

    // MARK: - Tab selection

    func testSelectionKeepsAStillEnabledChoice() {
        XCTAssertEqual(
            ProviderPresentation.selectedTab(stored: .codex, among: [.claude, .codex]),
            .codex
        )
    }

    func testSelectionFallsBackWhenTheChoiceIsDisabled() {
        XCTAssertEqual(
            ProviderPresentation.selectedTab(stored: .codex, among: [.claude, .githubCopilot]),
            .claude
        )
    }

    func testSelectionDefaultsToTheFirstEnabled() {
        XCTAssertEqual(
            ProviderPresentation.selectedTab(stored: nil, among: [.githubCopilot, .codex]),
            .githubCopilot
        )
    }

    func testSelectionIsEmptyWithNothingEnabled() {
        XCTAssertNil(ProviderPresentation.selectedTab(stored: .claude, among: []))
    }
}
