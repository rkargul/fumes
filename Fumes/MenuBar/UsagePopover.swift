import AppKit
import SwiftUI
import FumesCore

struct UsagePopoverView: View {
    @Bindable var manager: UsageManager
    let controller: MenuBarController

    /// The tab last picked, kept across opens and launches. UI state rather
    /// than a setting, so it stays out of `Preferences` and its migrations.
    /// Empty, or a provider since disabled, resolves through
    /// `ProviderPresentation.selectedTab`.
    @AppStorage("popover.selectedProvider") private var storedSelection = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar

            if manager.hasAnyProviderConnected {
                // Thirty seconds is enough for a minute-granularity reset
                // countdown and for data to visibly age, without re-rendering
                // every tab each second like the top bar does. The strip sits
                // inside it too, so its figures age and re-band with the rows.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    VStack(alignment: .leading, spacing: 0) {
                        if isTabbed {
                            ProviderTabBar(
                                providers: connectedProviders,
                                selection: selection,
                                tab: { tab(for: $0, now: context.date) }
                            )
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                        }
                        Divider()
                        tabBodies(now: context.date)
                    }
                }
            } else {
                emptyState
            }
        }
        .frame(width: 320)
    }

    /// Every provider's body stacked, with only the selected one showing.
    ///
    /// All of them stay laid out so the stack is as tall as the tallest, which
    /// keeps the popover from resizing on a tab switch: `NSPopover` re-anchors
    /// when its content changes height, and the frame and arrow visibly jump.
    /// It also keeps each tab's scroll position, and turns the switch into a
    /// crossfade rather than a relayout. A handful of rows per provider is
    /// nothing to keep alive.
    ///
    /// The height is measured rather than left to the scroll views, which take
    /// all the room they are offered: left alone, every tab stood at the full
    /// cap whatever it held, with the shortfall as dead space at the bottom.
    private func tabBodies(now: Date) -> some View {
        let selected = selectedProvider
        let tallest = connectedProviders.compactMap { contentHeights[$0] }.max()
        return ZStack(alignment: .topLeading) {
            ForEach(connectedProviders, id: \.self) { id in
                let isShown = id == selected
                ScrollView {
                    section(for: id, now: now)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            contentHeights[id] = $0
                        }
                }
                // Scrolls only once a tab outgrows the cap, and does not
                // rubber-band when it has nothing to scroll.
                .scrollBounceBehavior(.basedOnSize)
                .opacity(isShown ? 1 : 0)
                .allowsHitTesting(isShown)
                // Invisible is not unfocusable: without this, Full Keyboard Access
                // still tabs onto the buttons of every hidden tab.
                .disabled(!isShown)
                .accessibilityHidden(!isShown)
            }
        }
        .frame(height: min(tallest ?? Self.maxBodyHeight, Self.maxBodyHeight))
    }

    /// Past this a tab scrolls rather than pushing the popover down the screen.
    private static let maxBodyHeight: CGFloat = 420

    /// Each tab's natural height, as last laid out. Kept across opens with the
    /// rest of the view, so a reopened popover is the right size at once.
    @State private var contentHeights: [ProviderID: CGFloat] = [:]

    private func section(for id: ProviderID, now: Date) -> some View {
        ProviderSection(
            id: id,
            state: manager.states[id] ?? .notConnected,
            now: now,
            thresholds: manager.preferences.thresholds,
            value: manager.preferences.popoverValue,
            refreshInterval: manager.preferences.refreshInterval,
            // The tab already names the provider.
            showsName: !isTabbed,
            onRetry: { Task { await manager.refresh(id, trigger: .manual) } },
            onConnect: { controller.openSettings() },
            onGrantAccess: { Task { await manager.grantAuthorization(for: id) } }
        )
    }

    private func tab(for id: ProviderID, now: Date) -> ProviderPresentation.Tab {
        ProviderPresentation.tab(
            for: manager.states[id] ?? .notConnected,
            provider: id,
            now: now,
            thresholds: manager.preferences.thresholds,
            value: manager.preferences.popoverValue,
            refreshInterval: manager.preferences.refreshInterval
        )
    }

    private var connectedProviders: [ProviderID] {
        ProviderID.allCases.filter { manager.preferences.enabledProviders.contains($0) }
    }

    /// One provider needs no tabs: its body renders on its own, as it always has.
    private var isTabbed: Bool { connectedProviders.count > 1 }

    private var selectedProvider: ProviderID? {
        ProviderPresentation.selectedTab(
            stored: ProviderID(rawValue: storedSelection), among: connectedProviders
        )
    }

    private var selection: Binding<ProviderID?> {
        Binding(
            get: { selectedProvider },
            set: { storedSelection = $0?.rawValue ?? "" }
        )
    }

    /// Under a minute reads "just now" rather than counting seconds, so the
    /// text only changes on the minute and a slow tick is enough.
    private func updatedText(now: Date) -> String {
        if let last = manager.lastUpdated, now.timeIntervalSince(last) < 60 {
            return "Updated just now"
        }
        return UsageFormatting.relativeUpdatedString(from: manager.lastUpdated, now: now)
    }

    private var topBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(AppInfo.name)
                .font(.headline)

            Spacer(minLength: 8)

            // Re-renders every few seconds; the text is coarse under a minute
            // ("just now"), so a per-second tick would only redraw identical text.
            TimelineView(.periodic(from: .now, by: 5)) { context in
                HStack(spacing: 4) {
                    if !manager.isOnline {
                        Text("Offline")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text(updatedText(now: context.date))
                    .secondaryCaption()
                }
                .lineLimit(1)
            }

            Button {
                Task { await manager.refreshAll(trigger: .manual) }
            } label: {
                // The icon keeps its slot while hidden so the bar doesn't
                // shift when the spinner takes its place.
                Image(systemName: "arrow.clockwise")
                    .opacity(manager.isRefreshing ? 0 : 1)
                    .overlay {
                        if manager.isRefreshing {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r", modifiers: .command)
            .help("Refresh now")
            .accessibilityLabel("Refresh now")
            .accessibilityValue(manager.isRefreshing ? "Updating" : "")
            .disabled(manager.isRefreshing)

            Button {
                controller.openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No providers connected.")
                .font(.subheadline)
            Text("Connect a provider to start monitoring your usage.")
                .secondaryCaption()
            Button("Connect a Provider…") { controller.openSettings() }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }
}

/// One provider's block: name, plan, and a row per quota window.
private struct ProviderSection: View {
    let id: ProviderID
    let state: ProviderState
    let now: Date
    /// The user's notification thresholds, so the bar colors band exactly where
    /// the alerts fire and where the menu bar already bands.
    let thresholds: [Double]
    /// Whether each row counts what has been spent or what is left.
    let value: UsageValue
    /// Threaded into `ProviderPresentation.row` so staleness matches the
    /// user's configured polling cadence instead of the five-minute default.
    let refreshInterval: RefreshInterval
    /// False under a tab, which already shows the icon and the name; the plan
    /// and the quick link move to the front of the header instead.
    let showsName: Bool
    let onRetry: () -> Void
    let onConnect: () -> Void
    let onGrantAccess: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if showsName {
                    // The same mark the menu bar uses, in the same color, so the
                    // two surfaces read as one thing. Not gated on
                    // `showProviderDots`: that setting exists to buy back menu bar
                    // width, which the popover is not short of.
                    ProviderIconView(id: id, size: 12)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    Text(id.displayName)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if let plan = state.usage?.planName {
                        Text(plan)
                            .secondaryCaption(.caption2)
                    }
                } else {
                    Text(state.usage?.planName ?? id.displayName)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                Button {
                    open(id.quickLink)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(id.quickLink.title)
                .accessibilityLabel(id.quickLink.title)
            }

            content
        }
    }

    @ViewBuilder
    private var content: some View {
        // What to render is decided in FumesCore, where it is testable. This is
        // only the rendering.
        switch ProviderPresentation.row(for: state, provider: id, now: now, refreshInterval: refreshInterval) {
        case .message(let text, let action):
            MessageRow(
                text: text,
                actionTitle: action?.title,
                action: action.map { perform($0) }
            )

        case .working(let text):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(text).font(.caption).foregroundStyle(.secondary)
            }

        case .limits(let limits, let details, let isStale, let note, let action):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(limits) { limit in
                    LimitRow(
                        limit: limit, provider: id, isStale: isStale, now: now,
                        thresholds: thresholds, value: value
                    )
                }
                ForEach(details) { detail in
                    DetailRow(detail: detail, now: now)
                }
                if let note {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let action {
                    Button(action.title, action: perform(action))
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }

        case .failure(let title, let message, let suggestion, let action):
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                Text(message)
                    .secondaryCaption(.caption2)
                if let suggestion {
                    Text(suggestion)
                        .secondaryCaption(.caption2)
                }
                Button(action.title, action: perform(action))
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    /// Prefers an installed native app, else the web page.
    private func open(_ link: ProviderLink) {
        let workspace = NSWorkspace.shared
        for bundleID in link.appBundleIdentifiers {
            if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
                workspace.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        }
        workspace.open(link.url)
    }

    private func perform(_ action: ProviderPresentation.Action) -> () -> Void {
        switch action.kind {
        case .connect: onConnect
        case .retry: onRetry
        case .grantAccess: onGrantAccess
        }
    }
}

private struct LimitRow: View {
    let limit: UsageLimit
    let provider: ProviderID
    let isStale: Bool
    let now: Date
    let thresholds: [Double]
    let value: UsageValue

    var body: some View {
        // Derived once per render and reused below.
        let pace = UsagePace(for: limit, now: now)
        // The window has rolled over since this figure was fetched, so it
        // describes one that has ended. Dimmed like stale data and drawn
        // without a severity color, matching the pending glyph in the menu bar.
        let hasReset = UsageFormatting.hasReset(limit, now: now)
        let tint = hasReset ? ProviderTint.barColor(for: provider, severity: .healthy) : tint
        let quantity = quantity
        let summary = UsageFormatting.usageSummary(for: limit, as: value)

        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(limit.name)
                    .font(.caption.weight(.medium))
                Spacer()
                Text(summary)
                    .secondaryCaption()
                    .monospacedDigit()
            }

            if let percentage = limit.percentage {
                UsageBar(
                    fill: shown(percentage / 100),
                    tint: tint,
                    ticks: thresholds.filter { $0 > 0 && $0 < 100 }.map { shown($0 / 100) },
                    pace: pace.map { shown($0.elapsedFraction) }
                )
                .opacity(isStale || hasReset ? 0.5 : 1)
            }

            // Quantity, reset and pace share one line, which is what keeps the
            // tallest tab short. One string rather than an HStack, so the rare
            // row with all three wraps like a sentence instead of truncating.
            let caption = [
                quantity,
                UsageFormatting.resetDescription(for: limit.resetDate, now: now),
                UsageFormatting.paceDescription(for: pace),
            ].compactMap { $0 }.joined(separator: " · ")
            if !caption.isEmpty {
                Text(caption)
                    .secondaryCaption(.caption2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(limit.name). \(summary)")
        .accessibilityValue(
            limit.percentage.map { "\((shown($0 / 100) * 100).rounded().saturatedInt)%" } ?? ""
        )
    }

    /// A used fraction as the bar draws it: counting down from full when the
    /// user reads remaining, so the fill and every tick on it mirror together.
    private func shown(_ usedFraction: Double) -> Double {
        value == .used ? usedFraction : 1 - usedFraction
    }

    /// The absolute figures, dropped when they only repeat the line above.
    ///
    /// An unlimited quota reads "Unlimited" in both places, which was one
    /// "Unlimited" too many. A metered one carries something the percentage
    /// does not, `120 of 300 credits`, and keeps its line. Computed once rather
    /// than called twice, which is also what the `·` decision was reading.
    private var quantity: String? {
        guard !limit.isUnlimited else { return nil }
        return UsageFormatting.quantityDescription(for: limit)
    }

    /// Banded by the user's own thresholds, not the hardcoded 75 and 90.
    ///
    /// The menu bar was fixed to do this and the popover was not, so moving your
    /// thresholds produced a bar still showing a healthy fill next to a menu bar
    /// already showing red.
    ///
    /// Which colors those bands are, and why a healthy bar is the provider's
    /// own color rather than green, is `ProviderTint.barColor`.
    private var tint: Color {
        ProviderTint.barColor(
            for: provider, severity: limit.severity(thresholds: thresholds)
        )
    }
}

/// A quota's fill, with faint ticks where notifications fire and a stronger
/// one where even spending would have reached by now.
private struct UsageBar: View {
    let fill: Double
    let tint: Color
    let ticks: [Double]
    let pace: Double?

    private let barHeight: CGFloat = 6
    /// Taller than the bar so the pace tick reads as a marker rather than
    /// another threshold.
    private let paceHeight: CGFloat = 10

    var body: some View {
        Canvas { context, size in
            let bar = CGRect(
                x: 0, y: (size.height - barHeight) / 2, width: size.width, height: barHeight
            )
            let track = Path(roundedRect: bar, cornerRadius: barHeight / 2)

            var inside = context
            inside.clip(to: track)
            inside.fill(track, with: .style(.quaternary))
            inside.fill(
                Path(CGRect(x: 0, y: bar.minY, width: bar.width * clamped(fill), height: barHeight)),
                with: .color(tint)
            )
            for tick in ticks {
                inside.fill(
                    Path(CGRect(x: bar.width * tick - 0.5, y: bar.minY, width: 1, height: barHeight)),
                    with: .color(.primary.opacity(0.3))
                )
            }

            if let pace {
                let x = min(max(size.width * clamped(pace) - 1, 0), size.width - 2)
                context.fill(
                    Path(roundedRect: CGRect(x: x, y: 0, width: 2, height: size.height), cornerRadius: 1),
                    with: .color(.primary.opacity(0.8))
                )
            }
        }
        .frame(height: paceHeight)
    }

    private func clamped(_ fraction: Double) -> Double {
        min(max(fraction, 0), 1)
    }
}

/// An account fact with no bar, such as a credits balance.
private struct DetailRow: View {
    let detail: UsageDetail
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(detail.label)
                    .font(.caption.weight(.medium))
                Spacer()
                Text(detail.value)
                    .secondaryCaption()
                    .monospacedDigit()
            }
            if let expiry = UsageFormatting.nextExpiryDescription(for: detail.expiresAt, now: now) {
                Text(expiry)
                    .secondaryCaption(.caption2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MessageRow: View {
    let text: String
    let actionTitle: String?
    let action: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .secondaryCaption()
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }
}
