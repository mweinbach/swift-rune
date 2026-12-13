#if os(macOS) || os(Windows) || os(Linux)
import Foundation
#if os(Linux)
import CRuneLinux
#elseif os(Windows)
import CRuneWin32
#else
import AppKit
#endif

enum DesktopPointerBackend {
    static func hub() -> DesktopPointerHub {
        #if os(macOS)
        DesktopPointerHub(direct: true, start: observe)
        #else
        DesktopPointerHub(start: observe)
        #endif
    }

    #if os(Windows) || os(Linux)
    private final class Reader: Sendable {
        let receive: DesktopPointerHub.Sink
        init(_ receive: @escaping DesktopPointerHub.Sink) { self.receive = receive }

        func sample(_ x: Int32, _ y: Int32, _ kind: DesktopPointerKind) {
            receive(DesktopPointerHub.shared.primary.event(x, y, kind))
        }
    }

    private static func observe(_ receive: @escaping DesktopPointerHub.Sink)
        throws(DesktopPointerError) -> DesktopPointerHub.Stop {
        let reader = Reader(receive)
        let raw = Unmanaged.passUnretained(reader).toOpaque()
        #if os(Windows)
        let observer = rune_win_observe_desktop_pointer(raw) { context, x, y, message, data in
            guard let context, let kind = DesktopPointerMapping.windows(message, data) else { return }
            Unmanaged<Reader>.fromOpaque(context).takeUnretainedValue().sample(x, y, kind)
        }
        guard let observer else { throw .backend("unable to install the desktop mouse hook") }
        #else
        guard desktopPointerSupported() else { throw .unsupported }
        let observer = rune_linux_observe_desktop_pointer(raw) { context, x, y, phase, detail in
            guard let context else { return }
            let kind: DesktopPointerKind
            if phase == 0 {
                kind = .move
            } else {
                guard let button = DesktopPointerMapping.x11Button(detail) else { return }
                kind = phase == 1 ? .down(button) : .up(button)
            }
            Unmanaged<Reader>.fromOpaque(context).takeUnretainedValue().sample(x, y, kind)
        }
        guard let observer else { throw .backend("unable to open an XInput2 pointer observer") }
        #endif
        let address = UInt(bitPattern: observer)
        return {
            // The native API joins or detaches the reader before returning.
            withExtendedLifetime(reader) {
                #if os(Windows)
                rune_win_mouse_unwatch(OpaquePointer(bitPattern: address))
                #else
                rune_linux_unobserve_desktop_pointer(OpaquePointer(bitPattern: address))
                #endif
            }
        }
    }
    #else
    @MainActor private final class Monitors {
        let local: Any
        let global: Any
        init?(_ receive: @escaping DesktopPointerHub.Sink) {
            let mask: NSEvent.EventTypeMask = [
                .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                .leftMouseDown, .rightMouseDown, .otherMouseDown,
                .leftMouseUp, .rightMouseUp, .otherMouseUp,
            ]
            let emit: @MainActor @Sendable (NSEvent) -> Void = { event in
                let position = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
                guard let top = NSScreen.screens.first?.frame.maxY else { return }
                let kind: DesktopPointerKind
                switch event.type {
                case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: kind = .move
                case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                    kind = .down(DesktopPointerMapping.macButton(event.buttonNumber))
                case .leftMouseUp, .rightMouseUp, .otherMouseUp:
                    kind = .up(DesktopPointerMapping.macButton(event.buttonNumber))
                default: return
                }
                receive(DesktopPointerMapping.appKit(x: position.x, y: position.y, top: top, kind: kind))
            }
            let forward: @Sendable (NSEvent) -> Void = { event in
                // AppKit invokes both monitor kinds synchronously on the main
                // thread. The event stays on that thread and never escapes.
                nonisolated(unsafe) let sample = event
                MainActor.assumeIsolated { emit(sample) }
            }
            guard let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
                forward(event)
                return event
            }) else { return nil }
            guard let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: forward) else {
                NSEvent.removeMonitor(local)
                return nil
            }
            self.local = local
            self.global = global
        }

        func stop() {
            NSEvent.removeMonitor(global)
            NSEvent.removeMonitor(local)
        }
    }

    private static func observe(_ receive: @escaping DesktopPointerHub.Sink)
        throws(DesktopPointerError) -> DesktopPointerHub.Stop {
        guard let monitors = MainActor.assumeIsolated({ Monitors(receive) }) else { throw .permissionDenied }
        return { MainActor.assumeIsolated { monitors.stop() } }
    }
    #endif
}
#endif
