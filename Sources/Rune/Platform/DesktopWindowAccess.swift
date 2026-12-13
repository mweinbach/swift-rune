#if os(Windows) || os(Linux)
import Foundation
#if os(Windows)
import CRuneWin32
#else
import CRuneLinux
import CRuneDesktopServices
#endif

/// WindowHandle can outlive its native window or be called off the event-loop thread.
/// Only the owning thread queries the native window, changes its input region, or destroys it.
final class DesktopWindowAccess: @unchecked Sendable {
    private let owner = Thread.current
    private let condition = NSCondition()
    private var window: OpaquePointer?
    private var pending: [() -> Void] = []
    private let wake: @Sendable () -> Void

    func nativeHandles() -> NativeWindowBorrow? {
        guard Thread.current === owner, let window else { return nil }
        #if os(Windows)
        guard let hwnd = rune_win_hwnd(window) else { return nil }
        return NativeWindowBorrow(window: .win32(hwnd: hwnd), display: .windows) {
            rune_win_raise_without_focus(window) != 0
        }
        #else
        var raw = RuneLinuxNativeHandles()
        guard rune_linux_native_handles(window, &raw) != 0, let display = raw.display else { return nil }
        if let surface = raw.surface {
            return NativeWindowBorrow(window: .wayland(surface: OpaquePointer(surface)),
                                      display: .wayland(display: OpaquePointer(display)), raise: { false })
        }
        guard raw.xid != 0 else { return nil }
        return NativeWindowBorrow(window: .xlib(window: UInt(raw.xid)),
                                  display: .xlib(display: OpaquePointer(display), screen: raw.screen),
                                  raise: { false })
        #endif
    }

    init(window: OpaquePointer, wake: @escaping @Sendable () -> Void) {
        self.window = window
        self.wake = wake
    }

    func placement() -> WindowPlacement? {
        withWindow { window in
            guard let window else { return nil }
            #if os(Windows)
            var p = RuneWinPlacement()
            guard rune_win_placement(window, &p) != 0 else { return nil }
            let restore = p.has_restore != 0 ? ((p.restore_x, p.restore_y), (p.restore_width, p.restore_height)) : nil
            #else
            var p = RuneLinuxPlacement()
            guard rune_linux_placement(window, &p) != 0 else { return nil }
            let restore: ((Int32, Int32), (UInt32, UInt32))? = nil
            #endif
            let display = p.display_width != 0 && p.display_height != 0
                ? ((p.display_x, p.display_y), (p.display_width, p.display_height)) : nil
            return WindowPlacement(position: (p.x, p.y), contentPosition: (p.content_x, p.content_y),
                                   contentSize: (p.width, p.height), scale: p.scale,
                                   maximized: p.maximized != 0, minimized: p.minimized != 0,
                                   fullScreen: p.fullscreen != 0, restore: restore, display: display)
        }
    }

    func outerSize() -> (Float, Float)? {
        withWindow { window in
            guard let window else { return nil }
            var width: UInt32 = 0, height: UInt32 = 0
            #if os(Windows)
            var placement = RuneWinPlacement()
            guard rune_win_frame_geometry(window, &placement, &width, &height) != 0 else { return nil }
            #else
            var placement = RuneLinuxPlacement()
            if rune_linux_frame_geometry(window, &placement, &width, &height) == 0 {
                // Wayland supplies logical dimensions without a global position.
                var w: Int32 = 0, h: Int32 = 0, pw: Int32 = 0, ph: Int32 = 0
                rune_linux_size(window, &w, &h, &pw, &ph)
                return w > 0 && h > 0 ? (Float(w), Float(h)) : nil
            }
            #endif
            return WindowFrame.physicalOuterSizeToLogical((width, height), scale: placement.scale)
        }
    }

    func display() -> DisplayInfo? {
        withWindow { [weak self] window in
            guard window != nil, let placement = self?.placement(), let monitor = placement.display else { return nil }
            return MainActor.assumeIsolated {
                let attached = try? DesktopDisplays.connected()
                return attached?.first { $0.position == monitor.0 && $0.size == monitor.1 }
                    ?? DisplayInfo(position: monitor.0, size: monitor.1, scale: placement.scale)
            }
        }
    }

    func setPointerPosition(x: Double, y: Double) throws {
        let result: Result<Void, any Error> = withWindow { window in
            guard let window else { return .failure(WindowHandleError.closed) }
            #if os(Windows)
            let status = rune_win_pointer_position(window, x, y)
            #else
            let status = rune_linux_is_x11()
                ? rune_linux_x11_pointer_position(window, x, y)
                : rune_desktop_wayland_pointer_position(rune_linux_id(window), x, y)
            #endif
            switch status {
            case 1: return .success(())
            case -1: return .failure(PointerPositionError.unsupported)
            case -2: return .failure(PointerPositionError.outsideWindow)
            case -3: return .failure(PointerPositionError.pointerNotOverWindow)
            default: return .failure(PointerPositionError.nativeFailure)
            }
        }
        try result.get()
    }

    #if os(Windows)
    func concealment(_ command: WindowConcealment.Command) -> Bool {
        // The native hide branch releases DWM visibility and pointer styles
        // together after ShowWindow. A queued hide must not reveal the drag.
        if case .hidden = command { return true }
        return withWindow { window in
            guard let window else { return false }
            switch command {
            case .query: return rune_win_is_concealed(window) != 0
            case .set(let on): return rune_win_set_concealed(window, on ? 1 : 0) != 0
            case .hidden: return true
            }
        }
    }
    #endif

    func setClickThrough(_ enabled: Bool) -> Result<Void, any Error> {
        withWindow { window in
            guard let window else { return .failure(DesktopWindowError("Window is closed")) }
            #if os(Windows)
            guard rune_win_click_through(window, enabled ? 1 : 0) != 0 else {
                return .failure(DesktopWindowError("Windows could not change window hit testing"))
            }
            #else
            guard rune_linux_click_through(window, enabled ? 1 : 0) != 0 else {
                return .failure(DesktopWindowError(String(cString: rune_linux_error())))
            }
            #endif
            return .success(())
        }
    }

    private func withWindow<T>(_ work: @escaping (OpaquePointer?) -> T) -> T {
        if Thread.current === owner { return work(window) }
        condition.lock()
        guard window != nil else {
            condition.unlock()
            return work(nil)
        }
        var answer: T?
        pending.append { [self] in
            let value = work(window)
            condition.lock()
            answer = .some(value)
            condition.broadcast()
            condition.unlock()
        }
        condition.unlock()
        wake()
        condition.lock()
        while answer == nil { condition.wait() }
        defer { condition.unlock() }
        return answer!
    }

    /// Completes requests on the native event thread, including waiters racing with teardown.
    func drain(closing: Bool = false) {
        condition.lock()
        if closing { window = nil }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        condition.unlock()
        for call in batch { call() }
    }
}
#endif
