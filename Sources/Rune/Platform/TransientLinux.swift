#if os(Linux)
import Foundation
import CRuneLinux

/// Linux host side of `App.transientFor` / `App.modal` (upstream 5c98fb07e,
/// `window/host/create/mod.rs`): applies the parent before the window maps and records the outcome
/// on its `WindowHandle`. In-process parents are found through the live window registry.
@MainActor
enum LinuxTransientHost {
    private static var windows: [ObjectIdentifier: (handle: WeakHandle, window: OpaquePointer)] = [:]

    private final class WeakHandle {
        weak var value: WindowHandle?
        init(_ value: WindowHandle) { self.value = value }
    }

    /// Registers `window` as `handle`'s native window, so other windows can name it as a parent.
    static func register(_ handle: WindowHandle, window: OpaquePointer) {
        windows = windows.filter { $0.value.handle.value != nil }
        windows[ObjectIdentifier(handle)] = (WeakHandle(handle), window)
        handle.setTransientNativeWindow(live: true)
    }

    static func window(for handle: WindowHandle) -> OpaquePointer? {
        guard let entry = windows[ObjectIdentifier(handle)], entry.handle.value === handle else { return nil }
        return entry.window
    }

    /// Shows `window` (when `show`), attaching its transient parent first: X11 hints go on the hidden
    /// window; a Wayland toplevel exists only once SDL shows it, before its first buffer.
    static func show(_ window: OpaquePointer, handle: WindowHandle, spec: TransientSpec, show: Bool) {
        guard let parent = spec.parent else {
            if show { rune_linux_show(window) }
            return
        }
        var raw = attach(window, parent: parent, modal: spec.isModal)
        if show {
            rune_linux_show(window)
            if raw == 0 { raw = attach(window, parent: parent, modal: spec.isModal) }
        }
        handle.setTransientOutcome(TransientOutcome.fromRaw(UInt8(clamping: raw)))
    }

    /// SDL destroys the Wayland role on hide. Tear down foreign imports and
    /// modal dialogs first, so a later reveal attaches to the new role.
    static func hide(_ window: OpaquePointer, handle: WindowHandle, spec: TransientSpec) {
        WaylandToplevelReporter.detach(window)
        guard rune_linux_is_wayland(), spec.parent != nil else { return }
        rune_linux_transient_release(window)
        handle.setTransientOutcome(nil)
    }

    /// Drops the window's transient proxies before it closes and clears its outcome.
    static func release(_ handle: WindowHandle, window: OpaquePointer) {
        WaylandToplevelReporter.detach(window)
        rune_linux_transient_release(window)
        windows.removeValue(forKey: ObjectIdentifier(handle))
        if windows.isEmpty { rune_linux_transient_shutdown() }
        handle.setTransientNativeWindow(live: false)
    }

    private static func attach(_ window: OpaquePointer, parent: TransientParent, modal: Bool) -> Int32 {
        switch parent {
        case .waylandXdgForeign(let foreign):
            guard TransientSpec.isValidWaylandHandle(foreign) else {
                return Int32(TransientOutcome.toRaw(.parentGone))
            }
            return foreign.withCString { rune_linux_transient_attach(window, 1, $0, 0, nil, modal) }
        case .x11Window(let xid):
            return rune_linux_transient_attach(window, 2, nil, xid, nil, modal)
        case .window(let parentHandle):
            guard let entry = windows[ObjectIdentifier(parentHandle)], entry.handle.value === parentHandle else {
                return Int32(TransientOutcome.toRaw(.parentGone))
            }
            return rune_linux_transient_attach(window, 3, nil, 0, entry.window, modal)
        }
    }
}
#endif
