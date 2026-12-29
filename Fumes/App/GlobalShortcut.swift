import AppKit
import Carbon.HIToolbox
import FumesCore

/// A system-wide hotkey that toggles the popover.
///
/// Carbon's `RegisterEventHotKey` rather than `NSEvent.addGlobalMonitorForEvents`:
/// it needs no Accessibility permission, and it consumes the keystroke so the
/// frontmost app never sees it. A global monitor can do neither.
@MainActor
final class GlobalShortcut {

    /// A key and its modifiers, in Carbon's terms.
    struct KeyCombo: Equatable {
        let keyCode: UInt32
        let modifiers: UInt32
        let display: String

        /// ⇧⌘U. Finder (Go to Utilities) and Mail (Mark as Unread) also use it
        /// while they are frontmost, which is why registering it is opt-in.
        static let `default` = KeyCombo(
            keyCode: UInt32(kVK_ANSI_U),
            modifiers: UInt32(cmdKey | shiftKey),
            display: "\u{21E7}\u{2318}U"
        )
    }

    let combo: KeyCombo
    private let onTrigger: @MainActor () -> Void
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    /// True while the combination is registered with the system.
    var isRegistered: Bool { hotKeyRef != nil }

    /// FourCC `FMSC`; only has to be distinct within this process.
    private static let signature: OSType = 0x464D_5343

    init(combo: KeyCombo = .default, onTrigger: @escaping @MainActor () -> Void) {
        self.combo = combo
        self.onTrigger = onTrigger
    }

    /// Registers or unregisters to match `enabled`. Safe to call repeatedly.
    func setEnabled(_ enabled: Bool) {
        enabled ? register() : unregister()
    }

    private func register() {
        guard hotKeyRef == nil else { return }

        if handlerRef == nil {
            var spec = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, _, userData in
                    guard let userData else { return OSStatus(eventNotHandledErr) }
                    let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(userData)
                        .takeUnretainedValue()
                    // Carbon delivers application events on the main thread.
                    MainActor.assumeIsolated { shortcut.onTrigger() }
                    return noErr
                },
                1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef
            )
            guard status == noErr else {
                Log.app.error("Global shortcut handler install failed: \(status)")
                return
            }
        }

        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(
            combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef
        )
        if status != noErr {
            // Most often `eventHotKeyExistsErr`: another app already owns it.
            hotKeyRef = nil
            Log.app.error("Global shortcut \(self.combo.display) could not be registered: \(status)")
        }
    }

    private func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }
}
