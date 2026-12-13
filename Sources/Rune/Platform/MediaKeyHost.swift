import Foundation

extension Runtime {
    /// The system owns transport keys unless this window explicitly opted in.
    @discardableResult
    internal func dispatchMediaKey(_ decoded: DecodedMediaKey, mods: Mods, at now: Double) -> Bool {
        guard mediaKeysEnabled else { return false }
        let event = KeyEvent(key: .media(decoded.key), mods: mods)
        if decoded.pressed {
            _ = keyDown(event, isRepeat: decoded.isRepeat, at: now)
            return true
        }
        return keyUp(event, at: now)
    }
}

#if os(macOS)
import AppKit

/// Auxiliary hardware buttons arrive outside normal keyDown/keyUp. Queue
/// recognized transport transitions for the active window to avoid reentering
/// the runtime from an AppKit local event monitor.
@MainActor
final class MacMediaKeyMonitor {
    private var monitor: Any?
    private var pending: [(DecodedMediaKey, Mods)] = []
    private var generation: UInt64 = 0

    func start(on window: NSWindow, enabled: @escaping @MainActor () -> Bool,
               send: @escaping @MainActor (DecodedMediaKey, Mods) -> Void) {
        stop()
        let current = generation
        monitor = NSEvent.addLocalMonitorForEvents(matching: .systemDefined) { [weak self, weak window] event in
            MainActor.assumeIsolated {
                guard let self, self.generation == current, window?.isKeyWindow == true, enabled(),
                      let key = MediaKey.decodeMacOSSystemDefined(
                        subtype: Int16(truncatingIfNeeded: event.subtype.rawValue), data1: event.data1
                      ) else { return event }
                let mods = MediaKey.modsFromMacOSFlags(event.modifierFlags.rawValue)
                self.pending.append((key, mods))
                if self.pending.count == 1 {
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == current else { return }
                        let batch = self.pending
                        self.pending.removeAll(keepingCapacity: true)
                        for (transition, flags) in batch where self.generation == current {
                            send(transition, flags)
                        }
                    }
                }
                return nil
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pending.removeAll()
        generation &+= 1
    }

    isolated deinit { stop() }
}
#endif
