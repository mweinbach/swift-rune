#if os(Linux)
import CRuneLinux
import Foundation

/// Application-owned Wayland layer hides. The display outlives the GTK layer
/// and can acknowledge its removal after the renderer and panel are gone.
@MainActor
enum LinuxOverlayHideSync {
    private struct Pending {
        let ticket: OpaquePointer
        let complete: (Bool) -> Void
    }

    private static var displays: [UUID: UnsafeMutableRawPointer] = [:]
    private static var pending: [UUID: Pending] = [:]

    static func remember(_ id: UUID, display: UnsafeMutableRawPointer?) {
        displays[id] = display
    }

    static func start<State>(_ handle: OverlayHandle<State>, epoch: UInt64) -> Bool {
        let id = handle.desktopID
        guard let display = displays[id] else { return false }
        guard handle.waitForHiddenSync(epoch: epoch) else { return true }
        cancel(id)
        guard let ticket = rune_overlay_hide_sync_begin(display) else {
            handle.finishAfterHidden(epoch: epoch, sync: false)
            return true
        }
        // A panel can release its last watch when the GPU is retired on hide.
        // Keep GTK dispatch alive solely for the outstanding display reply.
        LinuxOverlayPump.retain()
        pending[id] = Pending(ticket: ticket) { [weak handle] answered in
            handle?.finishAfterHidden(epoch: epoch, sync: answered)
        }
        return true
    }

    static func poll() {
        guard !pending.isEmpty else { return }
        var replies: [(Pending, Bool)] = []
        for (id, value) in pending {
            let result = rune_overlay_hide_sync_poll(value.ticket)
            if result == 0 { continue }
            cancel(id)
            replies.append((value, result > 0))
        }
        // A reply may show, close or queue another panel.
        for (item, answered) in replies { item.complete(answered) }
    }

    static func cancel(_ id: UUID) {
        guard let old = pending.removeValue(forKey: id) else { return }
        rune_overlay_hide_sync_cancel(old.ticket)
        LinuxOverlayPump.release()
    }

    static func forget(_ id: UUID) {
        cancel(id)
        displays.removeValue(forKey: id)
    }

    static func finish() {
        let abandoned = Array(pending.values)
        for id in pending.keys { cancel(id) }
        displays.removeAll()
        for item in abandoned { item.complete(false) }
    }
}
#endif
