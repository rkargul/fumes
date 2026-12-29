import Foundation

public enum RefreshInterval: Int, CaseIterable, Sendable, Identifiable {
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1800
    case manual = 0

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .oneMinute: "1 minute"
        case .fiveMinutes: "5 minutes"
        case .fifteenMinutes: "15 minutes"
        case .thirtyMinutes: "30 minutes"
        case .manual: "Manual"
        }
    }

    public var seconds: TimeInterval? {
        self == .manual ? nil : TimeInterval(rawValue)
    }
}

/// Optional glyph shown before the figures in the menu bar.
///
/// Off by default: an icon costs horizontal space in a strip the user did not
/// volunteer, and an update should not silently widen everybody's menu bar.
///
/// The case names are what gets persisted, not the symbol names, so a symbol can
/// be swapped for a better one here without invalidating anybody's stored choice.
/// Deliberately a short curated list: most SF Symbols are illegible at menu bar
/// size and offering all of them would mostly offer bad options.
public enum MenuBarIcon: String, Codable, Sendable, CaseIterable, Identifiable {
    /// `off` rather than `none`, which would collide with `Optional.none` at
    /// every call site that handles a `MenuBarIcon?`.
    case off
    case fuelpump
    case flame
    case smoke
    case gauge
    case bolt
    case chart
    case sparkles

    public var id: String { rawValue }

    /// Nil when no icon should be drawn at all.
    public var symbolName: String? {
        switch self {
        case .off: nil
        case .fuelpump: "fuelpump.fill"
        case .flame: "flame.fill"
        case .smoke: "smoke.fill"
        case .gauge: "gauge"
        case .bolt: "bolt.fill"
        case .chart: "chart.bar.fill"
        case .sparkles: "sparkles"
        }
    }

    public var displayName: String {
        switch self {
        case .off: "None"
        case .fuelpump: "Fuel pump"
        case .flame: "Flame"
        case .smoke: "Smoke"
        case .gauge: "Gauge"
        case .bolt: "Bolt"
        case .chart: "Bar chart"
        case .sparkles: "Sparkles"
        }
    }
}

/// How much of the menu bar item is drawn.
///
/// Layered over `showProviderDots` and `showPercentages` rather than replacing
/// them: `full` honors both exactly as before, and the narrower modes override
/// whichever of them would defeat their purpose (see `Preferences.menuBarStyle`).
public enum MenuBarDisplayMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Today's behavior: figures, plus whatever marks and countdowns are on.
    case full
    /// Figures only, in a smaller font. No marks, no countdowns.
    case compact
    /// Just each provider's colored mark. No text, minimal width.
    case iconsOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .full: "Full"
        case .compact: "Compact"
        case .iconsOnly: "Icons only"
        }
    }
}

/// User settings.
///
/// Deliberately holds no credentials of any kind. Those live only in the
/// Keychain, and nothing here should ever tempt a future change otherwise.
public struct Preferences: Codable, Sendable, Equatable {
    public var enabledProviders: Set<ProviderID>
    public var refreshIntervalRaw: Int
    public var notificationsEnabled: Bool
    public var thresholds: [Double]
    /// Marks each figure with a dot in the provider's own color. Stored under
    /// its old name `showProviderAbbreviations`, from when the mark was initials.
    public var showProviderDots: Bool
    public var showPercentages: Bool
    /// Appends the time until the shown window resets, for example `2h14m`.
    /// Off by default: it nearly doubles the width of each provider.
    public var showResetCountdown: Bool
    /// How two windows are arranged once both are asked for. Ignored when
    /// `menuBarWindow` names a single one.
    public var menuBarLayout: MenuBarLayout
    /// Which windows the menu bar reports. Retyped from `MenuBarWindow` when
    /// `both` was added; the key and every previously written value are
    /// unchanged, so nothing needed migrating.
    public var menuBarWindow: MenuBarWindows
    /// Whether the menu bar figure counts what has been spent or what is left.
    public var menuBarValue: UsageValue
    public var menuBarTextSize: MenuBarTextSize
    /// Turns the figure red once usage passes the highest notification
    /// threshold. Off leaves the menu bar entirely monochrome.
    public var colorHighUsage: Bool
    public var menuBarProviders: Set<ProviderID>
    public var menuBarDisplayMode: MenuBarDisplayMode
    /// Stored as the raw string so an unrecognized value from a newer build
    /// degrades to no icon rather than failing the decode.
    public var menuBarIconRaw: String
    /// Whether the system-wide shortcut that toggles the popover is registered.
    /// Off by default: the key combination is global, so registering it takes it
    /// from every other app, and that should be the user's call.
    public var globalShortcutEnabled: Bool
    /// The same question as `menuBarValue`, asked of the popover.
    ///
    /// Separate rather than shared: the menu bar is a glance and the popover is
    /// a read, and someone watching a budget burn down may well want the one
    /// counting up and the other counting down.
    public var popoverValue: UsageValue
    public var launchAtLogin: Bool
    public var hasCompletedFirstRun: Bool

    public var refreshInterval: RefreshInterval {
        get { RefreshInterval(rawValue: refreshIntervalRaw) ?? .fiveMinutes }
        set { refreshIntervalRaw = newValue.rawValue }
    }

    public var menuBarIcon: MenuBarIcon {
        get { MenuBarIcon(rawValue: menuBarIconRaw) ?? .off }
        set { menuBarIconRaw = newValue.rawValue }
    }

    public static let `default` = Preferences(
        enabledProviders: [],
        refreshIntervalRaw: RefreshInterval.fiveMinutes.rawValue,
        notificationsEnabled: true,
        thresholds: ThresholdTracker.defaultThresholds,
        showProviderDots: true,
        showPercentages: true,
        showResetCountdown: false,
        menuBarLayout: .twoLines,
        menuBarWindow: .headline,
        menuBarValue: .used,
        menuBarTextSize: .medium,
        colorHighUsage: true,
        menuBarProviders: Set(ProviderID.allCases),
        menuBarDisplayMode: .full,
        menuBarIconRaw: MenuBarIcon.off.rawValue,
        globalShortcutEnabled: false,
        popoverValue: .used,
        launchAtLogin: false,
        hasCompletedFirstRun: false
    )

    /// Restores how the app presents itself, and nothing else.
    ///
    /// Deliberately narrower than assigning `.default`. That would also empty
    /// `enabledProviders`, which disconnects every provider without calling
    /// `disconnect()` on any, so credentials would be left in the Keychain
    /// while the UI claimed nothing was connected. It would also re-run
    /// onboarding, which nobody asking to reset their display settings is
    /// asking for.
    ///
    /// Launch at login is left alone too: it is the system's state, mirrored
    /// here, and resetting the mirror would leave the two disagreeing.
    public mutating func resetDisplaySettings() {
        let fallback = Preferences.default
        refreshIntervalRaw = fallback.refreshIntervalRaw
        notificationsEnabled = fallback.notificationsEnabled
        thresholds = fallback.thresholds
        showProviderDots = fallback.showProviderDots
        showPercentages = fallback.showPercentages
        showResetCountdown = fallback.showResetCountdown
        menuBarLayout = fallback.menuBarLayout
        menuBarWindow = fallback.menuBarWindow
        menuBarValue = fallback.menuBarValue
        menuBarTextSize = fallback.menuBarTextSize
        colorHighUsage = fallback.colorHighUsage
        menuBarProviders = fallback.menuBarProviders
        menuBarDisplayMode = fallback.menuBarDisplayMode
        menuBarIconRaw = fallback.menuBarIconRaw
        globalShortcutEnabled = fallback.globalShortcutEnabled
        popoverValue = fallback.popoverValue
    }

    /// Decodes field by field, defaulting anything absent.
    ///
    /// The synthesised initializer fails the whole decode if a single field is
    /// missing, and `PreferencesStore.load()` swallows that failure and returns
    /// `.default`. Together those meant adding one new field would silently
    /// disconnect every provider and re-run onboarding for every existing user.
    ///
    /// `decodeIfPresent` on *every* field, including the ones that exist today,
    /// is what makes this safe for the next field as well as this one.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Preferences.default

        func value<T: Decodable>(_ key: CodingKeys, _ defaultValue: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? defaultValue
        }
        // One by one: a provider only a newer build knows would otherwise fail
        // the whole set and disconnect every other one.
        func providers(_ key: CodingKeys, _ defaultValue: Set<ProviderID>) -> Set<ProviderID> {
            value(key, [String]?.none).map { Set($0.compactMap(ProviderID.init)) } ?? defaultValue
        }

        enabledProviders = providers(.enabledProviders, fallback.enabledProviders)
        refreshIntervalRaw = value(.refreshIntervalRaw, fallback.refreshIntervalRaw)
        notificationsEnabled = value(.notificationsEnabled, fallback.notificationsEnabled)
        thresholds = value(.thresholds, fallback.thresholds)
        // Renamed from `showProviderAbbreviations` when the initials became a
        // dot. A blob written before the rename still holds the user's answer,
        // and it is the same question, so it is honored rather than reset.
        let legacy = try? decoder.container(keyedBy: LegacyCodingKeys.self)
        let legacyDots = try? legacy?.decodeIfPresent(
            Bool.self, forKey: .showProviderAbbreviations
        )
        showProviderDots = value(
            .showProviderDots, legacyDots.flatMap { $0 } ?? fallback.showProviderDots
        )
        showPercentages = value(.showPercentages, fallback.showPercentages)
        showResetCountdown = value(.showResetCountdown, fallback.showResetCountdown)
        menuBarLayout = value(.menuBarLayout, fallback.menuBarLayout)
        menuBarWindow = value(.menuBarWindow, fallback.menuBarWindow)
        menuBarValue = value(.menuBarValue, fallback.menuBarValue)
        menuBarTextSize = value(.menuBarTextSize, fallback.menuBarTextSize)
        // Spelled `colourHighUsage` until the project settled on US English.
        // Same question, and the user already answered it, so the old key is
        // honored rather than reset. Exactly the `showProviderDots` story below.
        let legacyColor = try? legacy?.decodeIfPresent(
            Bool.self, forKey: .colourHighUsage
        )
        colorHighUsage = value(
            .colorHighUsage, legacyColor.flatMap { $0 } ?? fallback.colorHighUsage
        )
        menuBarProviders = providers(.menuBarProviders, fallback.menuBarProviders)
        menuBarDisplayMode = value(.menuBarDisplayMode, fallback.menuBarDisplayMode)
        menuBarIconRaw = value(.menuBarIconRaw, fallback.menuBarIconRaw)
        globalShortcutEnabled = value(.globalShortcutEnabled, fallback.globalShortcutEnabled)
        popoverValue = value(.popoverValue, fallback.popoverValue)
        launchAtLogin = value(.launchAtLogin, fallback.launchAtLogin)
        hasCompletedFirstRun = value(.hasCompletedFirstRun, fallback.hasCompletedFirstRun)
    }

    /// Every parameter is required. `Preferences.default` is the only caller and
    /// the only place a default value should be written; five of these carried
    /// their own defaults too, which was a second copy nothing exercised.
    public init(
        enabledProviders: Set<ProviderID>,
        refreshIntervalRaw: Int,
        notificationsEnabled: Bool,
        thresholds: [Double],
        showProviderDots: Bool,
        showPercentages: Bool,
        showResetCountdown: Bool,
        menuBarLayout: MenuBarLayout,
        menuBarWindow: MenuBarWindows,
        menuBarValue: UsageValue,
        menuBarTextSize: MenuBarTextSize,
        colorHighUsage: Bool,
        menuBarProviders: Set<ProviderID>,
        menuBarDisplayMode: MenuBarDisplayMode,
        menuBarIconRaw: String,
        globalShortcutEnabled: Bool,
        popoverValue: UsageValue,
        launchAtLogin: Bool,
        hasCompletedFirstRun: Bool
    ) {
        self.enabledProviders = enabledProviders
        self.refreshIntervalRaw = refreshIntervalRaw
        self.notificationsEnabled = notificationsEnabled
        self.thresholds = thresholds
        self.showProviderDots = showProviderDots
        self.showPercentages = showPercentages
        self.showResetCountdown = showResetCountdown
        self.menuBarLayout = menuBarLayout
        self.menuBarWindow = menuBarWindow
        self.menuBarValue = menuBarValue
        self.menuBarTextSize = menuBarTextSize
        self.colorHighUsage = colorHighUsage
        self.menuBarProviders = menuBarProviders
        self.menuBarDisplayMode = menuBarDisplayMode
        self.menuBarIconRaw = menuBarIconRaw
        self.globalShortcutEnabled = globalShortcutEnabled
        self.popoverValue = popoverValue
        self.launchAtLogin = launchAtLogin
        self.hasCompletedFirstRun = hasCompletedFirstRun
    }

    /// The style the menu bar is actually drawn in: the user's choices with the
    /// display mode applied on top.
    ///
    /// One place, used by the status item and the settings preview alike, so the
    /// two cannot disagree about what a mode does.
    public var menuBarStyle: MenuBarStyle {
        var style = MenuBarStyle(preferences: self)
        switch menuBarDisplayMode {
        case .full:
            break
        case .compact:
            style.showProviderDots = false
            style.showResetCountdown = false
        case .iconsOnly:
            // The mark is the whole item, so it cannot be switched off. A single
            // headline window keeps it to one mark per provider; the second
            // window of a side by side pair carries no mark of its own.
            style.showProviderDots = true
            style.showResetCountdown = false
            style.windows = .headline
        }
        return style
    }

    /// Keys that no longer have a property, read on decode only.
    private enum LegacyCodingKeys: String, CodingKey {
        case showProviderAbbreviations
        /// The British spelling, written by every version before this one.
        case colourHighUsage
    }
}

/// Persists `Preferences` in UserDefaults. Safe because none of it is secret.
public final class PreferencesStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "preferences"
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// True when stored preferences existed but could not be read.
    ///
    /// Distinguishing this from "nothing stored yet" matters: a first launch
    /// should happily write defaults, whereas a corrupt or unreadable blob is
    /// somebody's real configuration and must not be quietly overwritten.
    public private(set) var didFailToLoad = false

    public func load() -> Preferences {
        lock.lock()
        defer { lock.unlock() }

        guard let data = defaults.data(forKey: key) else {
            didFailToLoad = false
            return .default
        }

        do {
            let decoded = try JSONDecoder().decode(Preferences.self, from: data)
            didFailToLoad = false
            return decoded
        } catch {
            // Should now be unreachable for shape changes, since every field
            // decodes optionally. Reaching it means genuine corruption.
            didFailToLoad = true
            Log.app.error("Stored preferences could not be decoded; using defaults without overwriting them")
            return .default
        }
    }

    public func save(_ preferences: Preferences) {
        lock.lock()
        defer { lock.unlock() }

        // Refuse to clobber a blob we failed to read, so a transient decode
        // problem cannot destroy a working configuration.
        guard !didFailToLoad else {
            Log.app.notice("Skipping preferences save: existing stored value could not be read")
            return
        }

        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: key)
    }

    /// Discards a stored value that could not be read, so saving can resume.
    ///
    /// Deliberately explicit rather than automatic. `save` refuses to overwrite an
    /// unreadable blob because that blob is somebody's real configuration, so
    /// throwing it away has to be the user's decision. Until they make it, every
    /// setting they change is silently lost on quit.
    public func discardUnreadableValue() {
        lock.lock()
        defer { lock.unlock() }

        defaults.removeObject(forKey: key)
        didFailToLoad = false
    }
}
