#if os(Linux)
import Foundation
import CRuneDesktopServices

struct WaylandPortalDriver: WaylandForeignExporterDriver {
    private var displays: [UInt: OpaquePointer] = [:]

    mutating func openDisplay(_ key: UInt) -> Bool {
        guard let controller = rune_wayland_export_open(key) else { return false }
        displays[key] = controller
        return true
    }

    func exportToplevel(displayKey: UInt, surfaceKey: UInt) -> UInt32? {
        let id = rune_wayland_export_toplevel(displays[displayKey], surfaceKey)
        return id == 0 ? nil : id
    }

    func destroyExported(displayKey: UInt, exportedId: UInt32, flush: Bool) {
        rune_wayland_export_destroy(displays[displayKey], exportedId, flush ? 1 : 0)
    }

    func takeHandle(displayKey: UInt, exportedId: UInt32) -> String? {
        guard let value = rune_wayland_export_take_handle(displays[displayKey], exportedId) else { return nil }
        defer { free(value) }
        return String(validatingCString: value)
    }

    func displayFailed(_ key: UInt) -> Bool {
        rune_wayland_export_dead(displays[key]) != 0
    }

    mutating func disarmDisplay(_ key: UInt) {
        rune_wayland_export_disarm(displays[key])
        closeDisplay(key)
    }

    mutating func closeDisplay(_ key: UInt) {
        rune_wayland_export_close(displays.removeValue(forKey: key))
    }
}

/// Window handles are queried only on the SDL owner thread. The file-dialog
/// worker receives a string and never touches SDL or the shared Wayland display.
@MainActor
enum LinuxPortalParents {
    private struct Window: Equatable {
        var xid: UInt32 = 0
        var display: UInt = 0
        var surface: UInt = 0
    }
    private static var hosts: Set<UInt32> = []
    private static var appID: String?
    private static var windows: [UInt32: Window] = [:]
    private static var cache = WaylandForeignDisplayCache(driver: WaylandPortalDriver())
    private static var focusedXid: UInt32 = 0

    static func attach(_ id: UInt32, appID: String?) {
        hosts.insert(id)
        if self.appID == nil { self.appID = appID }
    }

    static func focus(_ id: UInt32, _ focused: Bool) {
        guard hosts.contains(id) else { return }
        if focused {
            var current = Window()
            guard rune_linux_parent_ids(id, &current.xid, &current.display, &current.surface) != 0 else {
                hide(id)
                return
            }
            if windows[id] != current { hide(id) }
            windows[id] = current
        }
        guard let window = windows[id] else { return }
        if focused { focusedXid = window.xid }
        else if focusedXid == window.xid { focusedXid = 0 }
        if window.surface != 0 {
            cache.windowFocus(displayKey: window.display, surfaceKey: window.surface, focused: focused)
        }
    }

    static func hide(_ id: UInt32) {
        guard let window = windows.removeValue(forKey: id) else { return }
        if window.xid == focusedXid { focusedXid = 0 }
        if window.surface != 0 { cache.windowHidden(surfaceKey: window.surface) }
    }

    static func detach(_ id: UInt32) {
        hide(id)
        hosts.remove(id)
        // Drop every proxy while the last session still owns the display.
        if hosts.isEmpty {
            cache.shutdown()
            appID = nil
        }
    }

    static func capture() -> DesktopFilePortal {
        DesktopFilePortal(window: parent(), appID: appID)
    }

    static func parent() -> String {
        WaylandForeign.portalParentWindow(xid: focusedXid, waylandHandle: cache.parentHandle())
    }
}
#endif
