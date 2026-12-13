#if os(macOS)
import AppKit

extension AppDragDestination {
    static func cocoa(
        slot: Int, runtime: any AppDragEndpoint, window: NSWindow, position: NSPoint, now: Double,
        prepare: @escaping () -> Void, redraw: @escaping () -> Void
    ) -> AppDragDestination {
        let visible = AppDragTargetCandidate.isVisible(
            shown: window.isVisible, minimized: window.isMiniaturized,
            clickThrough: window.ignoresMouseEvents, concealed: window.alphaValue <= 0
        )
        // Each window reports its origin in its own physical pixels. Reproject
        // the common desktop location when dragging between backing scales.
        let projected = MacOSWindowOrigin.physicalTopLeft(
            of: CGRect(origin: position, size: .zero), scale: window.backingScaleFactor
        )
        return AppDragDestination(
            slot: slot, runtime: runtime,
            nativeId: window.windowNumber > 0 ? UInt64(window.windowNumber) : nil,
            visible: visible, alwaysOnTop: window.level.rawValue > NSWindow.Level.normal.rawValue,
            now: now, projectedScreen: projected, prepare: prepare, redraw: redraw
        )
    }

    static func cocoaTopWindow(at position: NSPoint) -> AppDragTopWindow {
        let number = NSWindow.windowNumber(at: position, belowWindowWithWindowNumber: 0)
        return number > 0 ? .window(UInt64(number)) : .desktop
    }
}
#endif
