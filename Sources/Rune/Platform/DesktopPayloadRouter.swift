#if os(Linux) || os(Windows)
import RuneMotion
#if os(Linux)
import CRuneLinux
#else
import CRuneWin32
#endif

/// Shared only by the windows in a native event loop. Slots are weak, so
/// recently closed windows cannot retain either their model or their renderer.
@MainActor
final class DesktopPayloadRouter {
    private struct Entry {
        let slot: Int
        weak var session: (any DesktopWindowSession)?
    }

    private var hosts: [Entry] = []
    private var focus = AppDragFocusOrder()

    func attach(_ session: any DesktopWindowSession, slot: Int) {
        hosts.append(Entry(slot: slot, session: session))
        session.payloadRouter = self
        if session.payloadFocused { focus.promote(slot) }
    }

    func promote(_ session: any DesktopWindowSession) {
        if let entry = hosts.first(where: { $0.session === session }) { focus.promote(entry.slot) }
    }

    func dispatch(from session: any DesktopWindowSession, point: Vec2, release: Bool) -> Bool {
        guard let screen = session.payloadScreenPoint(point) else { return false }
        hosts.removeAll { $0.session == nil || $0.session?.closedForCleanup == true }
        focus.retain { slot in hosts.contains { $0.slot == slot } }
        var source: AppDragDestination?
        var peers: [AppDragDestination] = []
        for entry in hosts {
            guard let host = entry.session, host.running else { continue }
            let target = host.payloadDestination(slot: entry.slot)
            if host === session { source = target } else { peers.append(target) }
        }
        guard let source else { return false }
        #if os(Windows)
        let id = rune_win_drag_top_window_at(screen.0, screen.1)
        let top: AppDragTopWindow = id == 0 ? .desktop : .window(id)
        #else
        _ = screen
        let top = AppDragTopWindow.unsupported
        #endif
        return !CrossWindowAppDragRouting.route(source: source, point: point, release: release, top: top,
                                                peers: peers, focus: focus).sourceHandlesEvent
    }
}

extension DesktopWindowSession {
    fileprivate var payloadFocused: Bool { runtime.windowFocused }

    fileprivate func payloadScreenPoint(_ point: Vec2) -> (Int32, Int32)? {
        runtime.appDragScreenPoint(point)
    }

    fileprivate func payloadDestination(slot: Int) -> AppDragDestination {
        #if os(Windows)
        let id = UInt64(UInt(bitPattern: rune_win_hwnd(window)))
        let visible = rune_win_drag_target_visible(window) != 0
        let floating = app.windowOptionsValue.alwaysOnTop
        #else
        let id = UInt64(rune_linux_id(window))
        let visible = rune_linux_drag_target_visible(window)
        let floating = rune_linux_drag_target_topmost(window)
        #endif
        return AppDragDestination(
            slot: slot, runtime: runtime, nativeId: id, visible: visible,
            alwaysOnTop: floating, now: payloadClock,
            redraw: { [weak self] in self?.requestPayloadDraw() }
        )
    }

    func payloadPointerMove(to point: Vec2, _ deliver: () -> Bool) -> Bool {
        let active = runtime.ownsActiveAppDrag
        if active, payloadRouter?.dispatch(from: self, point: point, release: false) == true { return true }
        let changed = deliver()
        // A single move may lift the source over another window.
        if !active, runtime.ownsActiveAppDrag {
            _ = payloadRouter?.dispatch(from: self, point: point, release: false)
            return true
        }
        return changed
    }

    func payloadRelease(at point: Vec2) -> Bool {
        runtime.ownsActiveAppDrag && payloadRouter?.dispatch(from: self, point: point, release: true) == true
    }
}
#endif
