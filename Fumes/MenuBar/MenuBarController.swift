import AppKit
import SwiftUI
import Observation
import FumesCore

/// Owns the status item and the popover.
///
/// AppKit rather than `MenuBarExtra`: this needs precise control over popover
/// dismissal, a right-click menu, and a variable-width label that must not
/// jitter as the numbers change.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let manager: UsageManager
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var stalenessTicker: Task<Void, Never>?
    private var eventMonitor: Any?
    /// Present only while the title is drawn on two lines.
    private var stackedLabel: MenuBarLabelView?
    private let shortcut: GlobalShortcut?

    init(manager: UsageManager, shortcut: GlobalShortcut? = nil) {
        self.manager = manager
        self.shortcut = shortcut
        super.init()
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: UsagePopoverView(manager: manager, controller: self)
                .tint(AppAccent.color)
        )

        startObservingState()
        startStalenessTicker()
        updateLabel()
        shortcut?.setEnabled(manager.preferences.globalShortcutEnabled)
    }

    // MARK: - Label

    /// Redraws the title whenever observable state changes.
    ///
    /// `withObservationTracking` fires once per change, so it re-arms itself
    /// after each callback. Reading the values inside the tracked block is what
    /// registers them as dependencies.
    ///
    /// Re-arming comes before the redraw, which is what closes the gap.
    ///
    /// Doing it the other way round left a window between reading the state and
    /// registering interest in it again, and a change landing in that window was
    /// observed by nobody, so the label could sit stale until the minute ticker
    /// caught it. Re-arming first means any later change fires again, and the
    /// redraw that follows reads whatever has landed in the meantime, so nothing
    /// is missed either side of it.
    private func startObservingState() {
        withObservationTracking {
            _ = self.manager.states
            _ = self.manager.preferences
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.startObservingState()
                self.updateLabel()
                self.shortcut?.setEnabled(self.manager.preferences.globalShortcutEnabled)
            }
        }
    }

    /// Redraws once a minute so data can visibly age.
    ///
    /// Observation only fires when state changes, but staleness is a function
    /// of elapsed time: if refreshing simply stops, nothing changes and the
    /// numbers would keep looking fresh forever. One string rebuild per minute
    /// is far below anything measurable.
    private func startStalenessTicker() {
        stalenessTicker?.cancel()
        stalenessTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.updateLabel()
            }
        }
    }

    /// Everything the label is drawn from. Equal signatures draw identically,
    /// which lets unrelated preference writes and the minute ticker skip the
    /// rebuild of strings, tooltip and icon images.
    private struct LabelSignature: Equatable {
        let rows: [[UsageFormatting.MenuBarSegment]]
        let description: String
        let textSize: MenuBarTextSize
        let colorHighUsage: Bool
        let displayMode: MenuBarDisplayMode
        let icon: MenuBarIcon
    }

    private var lastSignature: LabelSignature?

    private func updateLabel() {
        guard let button = statusItem?.button else { return }

        let entries = manager.menuBarEntries
        let rows = UsageFormatting.menuBarRows(
            entries: entries, style: manager.preferences.menuBarStyle
        )
        let description = UsageFormatting.accessibilityDescription(
            entries: entries, appName: AppInfo.name,
            isConnected: manager.hasAnyProviderConnected,
            refreshInterval: manager.preferences.refreshInterval
        )
        let signature = LabelSignature(
            rows: rows, description: description,
            textSize: manager.preferences.menuBarTextSize,
            colorHighUsage: manager.preferences.colorHighUsage,
            displayMode: manager.preferences.menuBarDisplayMode,
            icon: manager.preferences.menuBarIcon
        )
        guard signature != lastSignature else { return }
        lastSignature = signature

        // Drawn from the same segments as the figures, so the glyph can only
        // ever agree with them.
        let glyph = MenuBarGlyph.image(
            manager.preferences.menuBarIcon,
            style: UsageFormatting.menuBarIconStyle(for: rows.flatMap { $0 }),
            highlightsCritical: manager.preferences.colorHighUsage,
            height: font(stacked: rows.count > 1).pointSize
        )

        if rows.count > 1 {
            drawStacked(rows, glyph: glyph, in: button)
        } else {
            drawSingleLine(rows.first ?? [], glyph: glyph, in: button)
        }

        button.toolTip = description
        button.setAccessibilityLabel(description)
    }

    /// The long-standing single line, drawn by the button itself.
    private func drawSingleLine(
        _ segments: [UsageFormatting.MenuBarSegment],
        glyph: NSImage?,
        in button: NSStatusBarButton
    ) {
        removeStackedLabel()
        statusItem?.length = NSStatusItem.variableLength

        let font = self.font(stacked: false)

        guard !segments.isEmpty else {
            // The chosen glyph already says which app this is, so with one on
            // the item is the glyph alone rather than the glyph and the name
            // saying it twice.
            if let glyph {
                button.image = glyph
                button.imagePosition = .imageOnly
                button.attributedTitle = NSAttributedString(string: "")
                return
            }

            // Nothing connected: a gauge glyph beside the name, so the item is
            // recognizable in the menu bar rather than reading as stray text.
            let icon = NSImage(
                systemSymbolName: "gauge.with.dots.needle.33percent",
                accessibilityDescription: nil
            )
            icon?.isTemplate = true
            button.image = icon
            button.imagePosition = .imageLeading
            button.attributedTitle = NSAttributedString(
                string: AppInfo.name,
                attributes: [.font: font, .foregroundColor: NSColor.labelColor]
            )
            return
        }

        button.image = glyph
        button.imagePosition = glyph == nil ? .noImage : .imageLeading
        button.attributedTitle = attributedRow(segments, font: font)
    }

    /// Short window on top, long window beneath it.
    ///
    /// The status item button draws one line only, so the two rows go through a
    /// view of our own and the button's own title is emptied to keep it from
    /// drawing underneath them.
    private func drawStacked(
        _ rows: [[UsageFormatting.MenuBarSegment]], glyph: NSImage?, in button: NSStatusBarButton
    ) {
        let view = stackedLabel ?? {
            let view = MenuBarLabelView()
            view.autoresizingMask = [.width, .height]
            button.addSubview(view)
            stackedLabel = view
            return view
        }()

        // The glyph belongs to the view here, which lays it out beside both rows.
        button.image = nil
        button.attributedTitle = NSAttributedString(string: "")
        view.leadingImage = glyph
        view.lineGap = manager.preferences.menuBarTextSize.stackedLineGap
        view.rows = rows.map { attributedRow($0, font: font(stacked: true)) }

        // Width has to be set on the status item; the view only follows it.
        statusItem?.length = view.fittingWidth
        view.frame = button.bounds
    }

    private func removeStackedLabel() {
        stackedLabel?.removeFromSuperview()
        stackedLabel = nil
    }

    /// One line of the title, with each provider colored from its OWN severity
    /// and staleness.
    ///
    /// Previously one worst-case severity was applied to the entire string, so a
    /// critical Claude turned a healthy Copilot red too.
    private func attributedRow(
        _ segments: [UsageFormatting.MenuBarSegment], font: NSFont
    ) -> NSAttributedString {
        let row = NSMutableAttributedString()

        // Aging data is dimmed rather than marked: quiet in the menu bar,
        // unmistakable next to a fresh reading. Dimming sits on top of severity
        // so a stale critical figure does not shout a number you cannot trust.
        func dimmed(_ color: NSColor, ifStale isStale: Bool) -> NSColor {
            isStale ? color.withAlphaComponent(ProviderIcon.TintRole.staleAlpha) : color
        }

        let iconsOnly = manager.preferences.menuBarDisplayMode == .iconsOnly

        for segment in segments {
            // How wide the gap is belongs to the segment: two windows of one
            // provider stand closer together than two providers do.
            if !segment.leadingSeparator.isEmpty {
                row.append(NSAttributedString(
                    string: segment.leadingSeparator, attributes: [.font: font]
                ))
            }

            // Icons only: the mark is the whole segment. It is tinted by
            // severity as well as provider, since the figure that would have
            // carried the warning is gone.
            if iconsOnly {
                if segment.markLength > 0 {
                    let isCritical = manager.preferences.colorHighUsage
                        && segment.emphasis == .critical
                    row.append(iconMark(
                        for: segment, font: font,
                        role: .init(critical: isCritical, isStale: segment.isStale)
                    ))
                }
                continue
            }

            let piece = NSMutableAttributedString(
                string: segment.text,
                attributes: [
                    .font: font,
                    .foregroundColor: dimmed(color(for: segment.emphasis), ifStale: segment.isStale)
                ]
            )

            // The mark says which provider; the figure says how it is doing.
            // Tinting them separately is what lets a provider stay recognizable
            // while its number goes red.
            if segment.markLength > 0 {
                piece.replaceCharacters(
                    in: NSRange(location: 0, length: 1),
                    with: iconMark(for: segment, font: font, role: .init(critical: false, isStale: segment.isStale))
                )
            }

            row.append(piece)
        }

        return row
    }

    /// The provider's icon standing in for the dot the core puts at the front of
    /// a marked segment. A touch taller than the digits so its detail survives
    /// at menu bar sizes, and centered on their cap height rather than sat on
    /// the baseline.
    private func iconMark(
        for segment: UsageFormatting.MenuBarSegment,
        font: NSFont,
        role: ProviderIcon.TintRole
    ) -> NSAttributedString {
        let height = (font.capHeight * 1.4).rounded()
        let attachment = NSTextAttachment()
        attachment.image = ProviderIcon.tinted(
            segment.providerID,
            role: role,
            height: height
        )
        attachment.bounds = CGRect(
            x: 0, y: ((font.capHeight - height) / 2).rounded(), width: height, height: height
        )
        return NSAttributedString(attachment: attachment)
    }

    /// Monospaced digits keep the item from twitching as the numbers change
    /// width, which is very visible in a menu bar. The size is the user's, and
    /// stacked rows are heavier because they are smaller.
    private func font(stacked: Bool) -> NSFont {
        NSFont.monospacedDigitSystemFont(
            ofSize: manager.preferences.menuBarDisplayMode.pointSize(
                manager.preferences.menuBarTextSize.pointSize(stacked: stacked)
            ),
            weight: stacked ? .medium : .regular
        )
    }

    /// The banding itself lives in `UsageFormatting.MenuBarEmphasis`, so this is
    /// only the mapping from role to color.
    private func color(for emphasis: UsageFormatting.MenuBarEmphasis) -> NSColor {
        // Turned off, the menu bar stays monochrome whatever the numbers do.
        // The popover and the notifications still say when a quota is nearly
        // gone, so nothing is hidden by this, only quietened.
        guard manager.preferences.colorHighUsage else { return .labelColor }

        return switch emphasis {
        case .critical: .systemRed
        case .normal: .labelColor
        }
    }

    // MARK: - Interaction

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    /// Opens the popover if it is not already open. Unlike `togglePopover`,
    /// safe to call from something that means "show me", such as a notification
    /// click, which must not close a popover that is already up.
    func showPopover() {
        guard !popover.isShown else { return }
        openPopover()
    }

    private func openPopover() {
        guard let button = statusItem?.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeKey()

        // Opening the popover is a refresh trigger, but the coordinator throttles
        // it so repeated opens cannot hammer a provider.
        Task { await manager.refreshAll(trigger: .popoverOpened) }

        // `.transient` misses clicks on other status items, which leaves the
        // popover stranded on screen.
        removeEventMonitor()
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.closePopover() }
        }
    }

    func closePopover() {
        popover.performClose(nil)
        removeEventMonitor()
    }

    private func removeEventMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    /// `.transient` closes the popover itself on Esc, on a click into another
    /// window and on app deactivation, none of which pass through
    /// `closePopover`. Removing the monitor here is what stops each of those
    /// leaving one behind for the next open to orphan.
    func popoverDidClose(_ notification: Notification) {
        removeEventMonitor()
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Refresh Now", action: #selector(refreshNow), keyEquivalent: "r")
            .target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
            .target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit \(AppInfo.name)", action: #selector(quit), keyEquivalent: "q")
            .target = self

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        // Detached again immediately so a left click still opens the popover.
        statusItem?.menu = nil
    }

    @objc private func refreshNow() {
        Task { await manager.refreshAll(trigger: .manual) }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Windows

    @objc func openSettings() {
        closePopover()
        present(
            \.settingsWindow,
            title: "\(AppInfo.name) Settings",
            size: SettingsView.defaultSize,
            minimumSize: SettingsView.minimumSize,
            // Remembers where you put it and how big you made it. Its own
            // defaults key, so nothing about window chrome ends up in the
            // preferences blob that migrations have to keep decodable.
            autosaveName: "FumesSettingsWindow",
            content: SettingsView(manager: manager, onShowFirstRun: { [weak self] in
                self?.showOnboarding()
            })
        )
    }

    func showOnboarding() {
        present(
            \.onboardingWindow,
            title: "Welcome to \(AppInfo.name)",
            size: NSSize(
                width: OnboardingView.windowSize.width,
                height: OnboardingView.windowSize.height
            ),
            content: OnboardingView(manager: manager) { [weak self] in
                self?.onboardingWindow?.close()
            }
        )
    }

    /// Brings the window held at `stored` forward, or builds one and keeps it
    /// there.
    ///
    /// Settings and onboarding differ only in title, size and content. The
    /// reuse-or-create dance around them, including activating the app because
    /// a menu bar accessory is usually not frontmost, was written out twice.
    ///
    /// The key path is what lets one function own the stored reference for both,
    /// so neither can forget to clear it or to set the delegate that does.
    private func present<Content: View>(
        _ stored: ReferenceWritableKeyPath<MenuBarController, NSWindow?>,
        title: String,
        size: NSSize,
        minimumSize: NSSize? = nil,
        autosaveName: String? = nil,
        content: Content
    ) {
        if let existing = self[keyPath: stored] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }

        let window = Self.makeWindow(
            title: title, size: size, minimumSize: minimumSize,
            autosaveName: autosaveName, content: content
        )
        window.delegate = self
        self[keyPath: stored] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// - Parameter minimumSize: pass a value to make the window resizable. Fixed
    ///   size windows clip rather than wrap once the system text size is raised.
    /// - Parameter autosaveName: pass a value to remember the frame across
    ///   openings and across launches.
    private static func makeWindow(
        title: String,
        size: NSSize,
        minimumSize: NSSize?,
        autosaveName: String?,
        content: some View
    ) -> NSWindow {
        var styleMask: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        if minimumSize != nil { styleMask.insert(.resizable) }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.contentViewController = NSHostingController(
            rootView: content.tint(AppAccent.color)
        )
        window.isReleasedWhenClosed = false
        if let minimumSize { window.contentMinSize = minimumSize }

        // Setting the name enables saving; restoring is a separate call, and it
        // reports whether there was anything stored to restore.
        if let autosaveName {
            window.setFrameAutosaveName(autosaveName)
            if window.setFrameUsingName(autosaveName) { return window }
        }
        window.center()
        return window
    }
}

extension MenuBarController: NSWindowDelegate {
    /// Main-actor isolated rather than nonisolated: `NSWindowDelegate` is
    /// already main-actor bound, and hopping through a Task here would mean
    /// sending a non-Sendable `Notification` across isolation.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow { settingsWindow = nil }
        if window === onboardingWindow { onboardingWindow = nil }
    }
}
