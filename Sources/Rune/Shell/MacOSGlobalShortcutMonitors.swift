#if os(macOS)
import AppKit

// macOS backend glue for b95c7652a (`shortcuts/macos.rs`): Carbon press+release reporting and the
// `NSEvent` modifier monitors that feed modifier double-press detection. Delegated by S3 (#152).

extension MacOSGlobalHotKeyBackend: MacOSGlobalHotKeyPhaseReporting {}

/// Owns the installed `NSEvent` monitors; releasing it removes them (`macos.rs::Monitors`).
private final class MacOSModifierMonitors: @unchecked Sendable {
    private let tokens: [Any]

    init(tokens: [Any]) { self.tokens = tokens }

    deinit {
        let tokens = self.tokens
        let remove: @Sendable () -> Void = { [box = MacOSModifierMonitors.Box(tokens)] in
            MainActor.assumeIsolated {
                for token in box.tokens { NSEvent.removeMonitor(token) }
            }
        }
        // The driver drops monitors on the main thread; hop there if a release ever happens elsewhere.
        if Thread.isMainThread { remove() } else { DispatchQueue.main.async(execute: remove) }
    }

    private final class Box: @unchecked Sendable {
        let tokens: [Any]
        init(_ tokens: [Any]) { self.tokens = tokens }
    }
}

extension MacOSGlobalHotKeyBackend: MacOSGlobalModifierMonitoring {
    /// Installs `flagsChanged` globally in its own monitor (works without Accessibility
    /// permission), `keyDown` in a second global monitor (cancels when Input Monitoring is
    /// granted), and a local monitor for both so in-app typing cancels (`macos.rs::ensure_monitors`).
    func installModifierMonitors(
        _ onEvent: @escaping @Sendable (MacOSModifierMonitorEvent) -> Void
    ) -> Result<AnyObject, ShortcutError> {
        @Sendable func dispatch(type: NSEvent.EventType, keyCode: UInt16, flags: UInt64, timestamp: Double) {
            switch type {
            case .flagsChanged:
                onEvent(.flagsChanged(keyCode: keyCode, flags: flags, timestampSeconds: timestamp))
            case .keyDown:
                onEvent(.keyDown)
            default:
                break
            }
        }
        var tokens: [Any] = []
        for mask in [NSEvent.EventTypeMask.flagsChanged, .keyDown] {
            if let token = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in
                dispatch(type: event.type, keyCode: event.keyCode, flags: UInt64(event.modifierFlags.rawValue), timestamp: event.timestamp)
            }) {
                tokens.append(token)
            }
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { event in
            dispatch(type: event.type, keyCode: event.keyCode, flags: UInt64(event.modifierFlags.rawValue), timestamp: event.timestamp)
            return event
        }) {
            tokens.append(local)
        }
        guard !tokens.isEmpty else {
            return .failure(.rejectedByOS("failed to install NSEvent modifier monitors"))
        }
        return .success(MacOSModifierMonitors(tokens: tokens))
    }
}
#endif
