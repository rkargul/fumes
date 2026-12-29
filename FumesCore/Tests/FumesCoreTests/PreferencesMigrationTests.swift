import XCTest
@testable import FumesCore

/// Guards the upgrade path.
///
/// `Preferences` is persisted as a JSON blob and `PreferencesStore.load()`
/// falls back to `.default` when decoding fails. Before the hand-written
/// `init(from:)`, adding any field made every stored blob undecodable, which
/// silently disconnected providers, re-showed the Claude terms disclosure and
/// re-ran onboarding for every existing user.
final class PreferencesMigrationTests: XCTestCase {

    /// Exactly the shape shipped before menu bar styles existed. Checked in as
    /// a literal so a future refactor of `Preferences` cannot quietly rewrite
    /// the thing this test is supposed to be defending against.
    private let v1Blob = """
    {
      "enabledProviders": ["claude", "github_copilot"],
      "refreshIntervalRaw": 900,
      "notificationsEnabled": false,
      "thresholds": [60, 80],
      "showProviderAbbreviations": false,
      "showPercentages": false,
      "menuBarProviders": ["claude"],
      "launchAtLogin": true,
      "claudeRiskAcknowledged": true,
      "hasCompletedFirstRun": true
    }
    """

    private func decode(_ json: String) throws -> Preferences {
        try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
    }

    func testV1BlobDecodesWithEveryFieldIntact() throws {
        let prefs = try decode(v1Blob)

        XCTAssertEqual(prefs.enabledProviders, [.claude, .githubCopilot])
        XCTAssertEqual(prefs.refreshIntervalRaw, 900)
        XCTAssertFalse(prefs.notificationsEnabled)
        XCTAssertEqual(prefs.thresholds, [60, 80])
        XCTAssertFalse(
            prefs.showProviderDots,
            "Renamed from showProviderAbbreviations; the stored answer is the same question"
        )
        XCTAssertFalse(prefs.showPercentages)
        XCTAssertEqual(prefs.menuBarProviders, [.claude])
        XCTAssertTrue(prefs.launchAtLogin)
    }

    /// The three that hurt most if they silently reset.
    func testUpgradeDoesNotLogTheUserOutOrReOnboardThem() throws {
        let prefs = try decode(v1Blob)

        XCTAssertEqual(prefs.enabledProviders, [.claude, .githubCopilot],
                       "Losing this disconnects every provider")
        XCTAssertTrue(prefs.hasCompletedFirstRun,
                      "Losing this re-runs onboarding")
    }

    /// The actual regression: a blob written by an older build has no key for a
    /// field added later, and that must not fail the whole decode.
    func testUnknownFutureFieldsAndMissingFieldsBothSurvive() throws {
        let sparse = """
        {"enabledProviders": ["claude"], "claudeRiskAcknowledged": true}
        """
        // A key that no longer exists is ignored, not an error.
        let prefs = try decode(sparse)

        XCTAssertEqual(prefs.enabledProviders, [.claude])
        // Everything absent falls back rather than throwing.
        XCTAssertEqual(prefs.refreshIntervalRaw, Preferences.default.refreshIntervalRaw)
        XCTAssertEqual(prefs.thresholds, Preferences.default.thresholds)
        XCTAssertEqual(prefs.notificationsEnabled, Preferences.default.notificationsEnabled)

        let withFutureKey = """
        {"enabledProviders": ["claude"], "menuBarStyleThatDoesNotExistYet": "arc"}
        """
        XCTAssertEqual(try decode(withFutureKey).enabledProviders, [.claude])
    }

    /// The rename is only safe if the old key is still read. Losing it would
    /// quietly switch the dots back on for anyone who had turned them off.
    func testTheRenamedDotsKeyIsReadFromItsOldName() throws {
        XCTAssertFalse(
            try decode(#"{"showProviderAbbreviations": false}"#).showProviderDots
        )
        XCTAssertTrue(
            try decode(#"{"showProviderAbbreviations": true}"#).showProviderDots
        )

        // The new name wins where a blob somehow carries both.
        let both = #"{"showProviderAbbreviations": true, "showProviderDots": false}"#
        XCTAssertFalse(try decode(both).showProviderDots)
    }

    /// Every menu bar style field defaults rather than throwing, and an
    /// unreadable enum value falls back instead of taking the blob with it.
    func testMenuBarStyleFieldsFallBackIndividually() throws {
        let nonsense = """
        {
          "enabledProviders": ["claude"],
          "menuBarLayout": "spiral",
          "menuBarWindow": "yesterday",
          "menuBarValue": "vibes",
          "menuBarTextSize": "enormous"
        }
        """
        let prefs = try decode(nonsense)

        XCTAssertEqual(prefs.enabledProviders, [.claude], "One bad field must not lose the rest")
        XCTAssertEqual(prefs.menuBarLayout, Preferences.default.menuBarLayout)
        XCTAssertEqual(prefs.menuBarWindow, Preferences.default.menuBarWindow)
        XCTAssertEqual(prefs.menuBarValue, Preferences.default.menuBarValue)
        XCTAssertEqual(prefs.menuBarTextSize, Preferences.default.menuBarTextSize)
    }

    /// `menuBarWindow` was retyped when `both` was added, and the claim that no
    /// migration was needed rests entirely on the raw values having stayed the
    /// same. Worth asserting rather than assuming.
    func testAWindowChosenBeforeBothExistedSurvives() throws {
        for stored in ["headline", "short", "long"] {
            let prefs = try decode(#"{"menuBarWindow": "\#(stored)"}"#)
            XCTAssertEqual(prefs.menuBarWindow.rawValue, stored)
        }

        XCTAssertEqual(try decode(#"{"menuBarWindow": "both"}"#).menuBarWindow, .both)
    }

    /// `colourHighUsage` became `colorHighUsage` when the project settled on US
    /// English. The key is persisted, so without the legacy fallback everyone
    /// who had switched the coloring off would have had it switched back on.
    func testTheBritishSpellingOfTheColorFlagIsStillHonored() throws {
        XCTAssertFalse(
            try decode(#"{"colourHighUsage": false}"#).colorHighUsage,
            "An answer written under the old spelling is the same answer"
        )
        XCTAssertTrue(try decode(#"{"colourHighUsage": true}"#).colorHighUsage)

        // The new spelling wins when a blob somehow carries both.
        let both = #"{"colourHighUsage": true, "colorHighUsage": false}"#
        XCTAssertFalse(try decode(both).colorHighUsage)

        XCTAssertEqual(
            try decode("{}").colorHighUsage, Preferences.default.colorHighUsage,
            "Neither spelling present still means the default"
        )
    }

    /// The popover's own figure is a new field, so an existing user has no
    /// value for it and must land on the default rather than losing the rest.
    func testAnAbsentPopoverFigureDefaults() throws {
        let prefs = try decode(#"{"enabledProviders": ["claude"]}"#)

        XCTAssertEqual(prefs.popoverValue, .used)
        XCTAssertEqual(prefs.enabledProviders, [.claude])
    }

    func testEmptyObjectDecodesToDefaults() throws {
        XCTAssertEqual(try decode("{}"), Preferences.default)
    }

    func testRoundTripIsLossless() throws {
        var prefs = Preferences.default
        prefs.enabledProviders = [.githubCopilot]
        prefs.thresholds = [42]
        prefs.hasCompletedFirstRun = true

        let data = try JSONEncoder().encode(prefs)
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: data), prefs)
    }

    // MARK: - Store behavior

    private func makeStore() -> (PreferencesStore, UserDefaults, () -> Void) {
        let name = "PreferencesMigrationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (PreferencesStore(defaults: defaults), defaults, {
            defaults.removePersistentDomain(forName: name)
        })
    }

    func testFirstLaunchWithNoStoredDataIsNotAFailure() {
        let (store, _, cleanup) = makeStore()
        defer { cleanup() }

        XCTAssertEqual(store.load(), .default)
        XCTAssertFalse(store.didFailToLoad, "Nothing stored yet is not a failure")

        var prefs = Preferences.default
        prefs.hasCompletedFirstRun = true
        store.save(prefs)
        XCTAssertTrue(store.load().hasCompletedFirstRun, "A first launch must be able to write")
    }

    func testStoredV1BlobLoadsThroughTheStore() {
        let (store, defaults, cleanup) = makeStore()
        defer { cleanup() }

        defaults.set(Data(v1Blob.utf8), forKey: "preferences")
        let loaded = store.load()

        XCTAssertFalse(store.didFailToLoad)
        XCTAssertTrue(loaded.hasCompletedFirstRun)
        XCTAssertEqual(loaded.enabledProviders, [.claude, .githubCopilot])
    }

    /// Corruption is somebody's real configuration. Overwriting it with defaults
    /// on the next save would destroy any chance of recovering it.
    func testGenuinelyCorruptDataIsNotOverwritten() {
        let (store, defaults, cleanup) = makeStore()
        defer { cleanup() }

        defaults.set(Data("this is not json".utf8), forKey: "preferences")

        XCTAssertEqual(store.load(), .default)
        XCTAssertTrue(store.didFailToLoad)

        store.save(.default)
        XCTAssertEqual(
            defaults.data(forKey: "preferences"),
            Data("this is not json".utf8),
            "The unreadable blob must be left alone, not clobbered"
        )
    }

    /// Refusing to save is right, but silently refusing forever is not: the user
    /// changes settings, sees them apply, and loses them on the next launch.
    /// Discarding the unreadable value is their call, and it has to be possible.
    func testDiscardingAnUnreadableValueLetsSavingResume() {
        let (store, defaults, cleanup) = makeStore()
        defer { cleanup() }

        defaults.set(Data("this is not json".utf8), forKey: "preferences")
        _ = store.load()
        XCTAssertTrue(store.didFailToLoad)

        store.discardUnreadableValue()
        XCTAssertFalse(store.didFailToLoad)

        var preferences = Preferences.default
        preferences.showResetCountdown = true
        store.save(preferences)

        XCTAssertEqual(store.load().showResetCountdown, true)
    }

    // MARK: - Menu bar icon, added after v1

    /// The v1 blob has no `menuBarIconRaw` key at all. It must decode to no icon,
    /// which is also the default, so an update never widens somebody's menu bar
    /// without them asking.
    func testAV1BlobGainsTheIconFieldTurnedOff() throws {
        let prefs = try decode(v1Blob)
        XCTAssertEqual(prefs.menuBarIcon, .off)
        XCTAssertNil(prefs.menuBarIcon.symbolName)

        // And nothing else shifted while the field was added.
        XCTAssertEqual(prefs.enabledProviders, [.claude, .githubCopilot])
        XCTAssertEqual(prefs.thresholds, [60, 80])
        XCTAssertTrue(prefs.hasCompletedFirstRun)
    }

    func testAStoredIconChoiceIsPreserved() throws {
        let blob = """
        {"enabledProviders": ["claude"], "menuBarIconRaw": "flame"}
        """
        XCTAssertEqual(try decode(blob).menuBarIcon, .flame)
    }

    /// A value written by a newer build that renamed or removed a case must fall
    /// back to no icon rather than failing the decode and resetting everything.
    func testAnUnrecognizedIconValueFallsBackWithoutLosingTheRest() throws {
        let blob = """
        {"enabledProviders": ["claude"], "claudeRiskAcknowledged": true,
         "menuBarIconRaw": "hologram-from-a-future-version"}
        """
        let prefs = try decode(blob)

        XCTAssertEqual(prefs.menuBarIcon, .off)
        XCTAssertEqual(prefs.enabledProviders, [.claude], "The rest of the blob must survive")
    }

    /// Written by a newer build that knows one more provider, then read by this one.
    func testAnUnrecognizedProviderDoesNotDisconnectTheOthers() throws {
        let blob = """
        {"enabledProviders":["claude","newer","codex"],"menuBarProviders":["codex","newer"]}
        """
        let decoded = try JSONDecoder().decode(Preferences.self, from: Data(blob.utf8))
        XCTAssertEqual(decoded.enabledProviders, [.claude, .codex])
        XCTAssertEqual(decoded.menuBarProviders, [.codex])
    }

    func testTheIconSurvivesARoundTrip() throws {
        var prefs = Preferences.default
        prefs.menuBarIcon = .fuelpump

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(Preferences.self, from: data)
        XCTAssertEqual(decoded.menuBarIcon, .fuelpump)
        XCTAssertEqual(decoded, prefs)
    }
}
