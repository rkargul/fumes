import XCTest
@testable import FumesCore

/// `resetDisplaySettings()` exists because the obvious implementation of a reset
/// button, assigning `Preferences.default`, is destructive in ways nobody asking
/// to reset their display settings intends.
final class PreferencesResetTests: XCTestCase {

    private var configured: Preferences {
        var preferences = Preferences.default
        preferences.enabledProviders = [.claude, .githubCopilot]
        preferences.refreshIntervalRaw = RefreshInterval.thirtyMinutes.rawValue
        preferences.notificationsEnabled = false
        preferences.thresholds = [60, 80]
        preferences.showProviderDots = false
        preferences.showPercentages = false
        preferences.showResetCountdown = true
        preferences.menuBarLayout = .oneLine
        preferences.menuBarWindow = .both
        preferences.menuBarValue = .remaining
        preferences.menuBarTextSize = .large
        preferences.colorHighUsage = false
        preferences.menuBarProviders = [.claude]
        preferences.menuBarDisplayMode = .compact
        preferences.menuBarIcon = .flame
        preferences.globalShortcutEnabled = true
        preferences.popoverValue = .remaining
        preferences.launchAtLogin = true
        preferences.hasCompletedFirstRun = true
        return preferences
    }

    func testDisplaySettingsGoBackToTheDefaults() {
        var preferences = configured
        preferences.resetDisplaySettings()

        let fallback = Preferences.default
        XCTAssertEqual(preferences.refreshInterval, fallback.refreshInterval)
        XCTAssertEqual(preferences.notificationsEnabled, fallback.notificationsEnabled)
        XCTAssertEqual(preferences.thresholds, fallback.thresholds)
        XCTAssertEqual(preferences.showProviderDots, fallback.showProviderDots)
        XCTAssertEqual(preferences.showPercentages, fallback.showPercentages)
        XCTAssertEqual(preferences.showResetCountdown, fallback.showResetCountdown)
        XCTAssertEqual(preferences.menuBarLayout, fallback.menuBarLayout)
        XCTAssertEqual(preferences.menuBarWindow, fallback.menuBarWindow)
        XCTAssertEqual(preferences.menuBarValue, fallback.menuBarValue)
        XCTAssertEqual(preferences.menuBarTextSize, fallback.menuBarTextSize)
        XCTAssertEqual(preferences.colorHighUsage, fallback.colorHighUsage)
        XCTAssertEqual(preferences.menuBarProviders, fallback.menuBarProviders)
        XCTAssertEqual(preferences.menuBarDisplayMode, fallback.menuBarDisplayMode)
        XCTAssertEqual(preferences.menuBarIcon, .off)
        XCTAssertEqual(preferences.globalShortcutEnabled, fallback.globalShortcutEnabled)
        XCTAssertEqual(preferences.popoverValue, fallback.popoverValue)
    }

    /// Emptying `enabledProviders` would disconnect every provider without
    /// calling `disconnect()` on any, leaving credentials in the Keychain while
    /// the UI claimed nothing was connected.
    func testConnectionsSurvive() {
        var preferences = configured
        preferences.resetDisplaySettings()
        XCTAssertEqual(preferences.enabledProviders, [.claude, .githubCopilot])
    }

    /// Re-showing the whole first-run window, to
    /// somebody who only wanted their menu bar options back would be a bug.
    func testConsentAndOnboardingSurvive() {
        var preferences = configured
        preferences.resetDisplaySettings()
        XCTAssertTrue(preferences.hasCompletedFirstRun)
    }

    /// The system owns this one, so resetting our record of it would only make
    /// the stored flag disagree with the login item that is still registered.
    func testLaunchAtLoginSurvives() {
        var preferences = configured
        preferences.resetDisplaySettings()
        XCTAssertTrue(preferences.launchAtLogin)
    }

    func testResetIsIdempotent() {
        var once = configured
        once.resetDisplaySettings()
        var twice = once
        twice.resetDisplaySettings()
        XCTAssertEqual(once, twice)
    }

    func testResettingAlreadyDefaultPreferencesChangesNothing() {
        var preferences = Preferences.default
        preferences.resetDisplaySettings()
        XCTAssertEqual(preferences, Preferences.default)
    }

    /// Everything the reset leaves alone is exactly the four fields that are not
    /// display settings. A new stored property that this method forgets shows up
    /// here as a difference from the default.
    func testOnlyConnectionsConsentOnboardingAndLoginDifferAfterAReset() {
        var preferences = configured
        preferences.resetDisplaySettings()

        var expected = Preferences.default
        expected.enabledProviders = [.claude, .githubCopilot]
        expected.launchAtLogin = true
        expected.hasCompletedFirstRun = true
        XCTAssertEqual(preferences, expected)
    }

    func testResetSurvivesAnEncodeDecodeRoundTrip() throws {
        var preferences = configured
        preferences.resetDisplaySettings()

        let data = try JSONEncoder().encode(preferences)
        let decoded = try JSONDecoder().decode(Preferences.self, from: data)
        XCTAssertEqual(decoded, preferences)
    }
}
