#if os(macOS)
import AppKit
import RuneMotion

/// AppKit's global points grow upwards. Rune reports a content origin in points
/// from the primary screen's top left, and winit reports desktop positions in
/// physical pixels using the window's own backing scale.
struct MacOSWindowOrigin {
    let points: Vec2?
    let pixels: (Int32, Int32)

    @MainActor init(window: NSWindow) {
        let content = window.contentRect(forFrameRect: window.frame)
        points = NSScreen.screens.first.map { Vec2(Float(content.minX), Float($0.frame.height - content.maxY)) }
        pixels = Self.physicalTopLeft(of: content, scale: Self.backingScale(of: window))
    }

    /// A hidden or prewarmed NSWindow can retain the scale of its last
    /// ordered screen after a move. Prepare its next surface at the new scale.
    @MainActor static func backingScale(of window: NSWindow) -> CGFloat {
        let native = window.backingScaleFactor
        if window.isVisible { return native }
        return MacWindowGeometry.displayScale(for: window.frame, fallback: native,
                                               screens: NSScreen.screens.map { ($0.frame, $0.backingScaleFactor) })
    }

    static func physicalTopLeft(of frame: CGRect, scale: CGFloat) -> (Int32, Int32) {
        let top = CGDisplayBounds(CGMainDisplayID()).height - frame.maxY
        return (MacWindowGeometry.physical(frame.minX, scale: scale),
                MacWindowGeometry.physical(top, scale: scale))
    }

    @MainActor static func setPosition(of window: NSWindow?, x: CGFloat, y: CGFloat) {
        guard let window, x.isFinite, y.isFinite else { return }
        let scale = backingScale(of: window)
        let top = CGDisplayBounds(CGMainDisplayID()).height - y / scale
        window.setFrameTopLeftPoint(NSPoint(x: x / scale, y: top))
    }
}

extension Runtime {
    @discardableResult
    func updateMacOSOrigin(_ origin: MacOSWindowOrigin?) -> Bool {
        setWindowPixels(origin?.pixels)
        return origin?.points.map { setWindowOrigin($0) } ?? false
    }
}

/// Tracks the native content location without querying window geometry on display ticks.
@MainActor
final class MacOSWindowOriginWatch {
    nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []

    init?(window: NSWindow?, update: @escaping @MainActor (MacOSWindowOrigin?) -> Void) {
        guard let window else { update(nil); return nil }
        let sync = { @MainActor [weak window] in update(window.map(MacOSWindowOrigin.init)) }
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeBackingPropertiesNotification, NSWindow.didChangeScreenNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            let object: AnyObject? = name == NSApplication.didChangeScreenParametersNotification ? nil : window
            tokens.append(center.addObserver(forName: name, object: object, queue: .main) { _ in
                MainActor.assumeIsolated { sync() }
            })
        }
        sync()
    }

    deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }
}
#endif
