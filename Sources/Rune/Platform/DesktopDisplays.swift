import Foundation
#if os(macOS)
import AppKit
import CoreGraphics
#elseif os(Linux)
import CRuneLinux
#elseif os(Windows)
import CRuneWin32
#endif

// MARK: - Display Change Diffing & Watch (`window/displays/watch.rs`, #2618, #2799)

/// Stable display diff key mirroring upstream `DisplayKey` (`window/displays/watch.rs`).
private enum DisplayDiffKey: Hashable {
    case native(NativeDisplayId)
    case fallback(name: String?, ordinal: Int)
}

private func buildDisplayDiffKeys(_ displays: [DisplayInfo]) -> [DisplayDiffKey] {
    var seenFallback: [String?: Int] = [:]
    return displays.map { display in
        if let native = display.nativeId {
            return .native(native)
        }
        let ordinal = seenFallback[display.name, default: 0]
        seenFallback[display.name] = ordinal + 1
        return .fallback(name: display.name, ordinal: ordinal)
    }
}

private func displayPropertiesChanged(_ a: DisplayInfo, _ b: DisplayInfo) -> Bool {
    a.name != b.name
        || a.position != b.position
        || a.size != b.size
        || a.scale != b.scale
        || a.primary != b.primary
}

/// Computes ordered display change events transitioning from `previous` to `current`:
/// `.removed` first (in `previous` order), then `.changed` (in `current` order),
/// then `.added` (in `current` order) (`window/displays/watch.rs::diff_displays`).
public func diffDisplays(previous: [DisplayInfo], current: [DisplayInfo]) -> [DisplayEvent] {
    let prevKeys = buildDisplayDiffKeys(previous)
    let currKeys = buildDisplayDiffKeys(current)

    var prevIndex: [DisplayDiffKey: Int] = [:]
    prevIndex.reserveCapacity(prevKeys.count)
    for (i, k) in prevKeys.enumerated() {
        prevIndex[k] = i
    }

    var currIndex: [DisplayDiffKey: Int] = [:]
    currIndex.reserveCapacity(currKeys.count)
    for (i, k) in currKeys.enumerated() {
        currIndex[k] = i
    }

    var events: [DisplayEvent] = []
    // 1. Removals first, so shells can tear down overlays for gone displays first.
    for (i, prev) in previous.enumerated() where currIndex[prevKeys[i]] == nil {
        events.append(.removed(prev))
    }
    // 2. Changes for displays that stayed connected with updated properties.
    for (i, curr) in current.enumerated() {
        if let pi = prevIndex[currKeys[i]], displayPropertiesChanged(previous[pi], curr) {
            events.append(.changed(curr))
        }
    }
    // 3. Additions last.
    for (i, curr) in current.enumerated() where prevIndex[currKeys[i]] == nil {
        events.append(.added(curr))
    }
    return events
}

/// Snapshot tracker and change detector backing `App.onDisplays` (`window/displays/watch.rs::DisplayWatch`).
public struct DisplayWatch: Sendable {
    public private(set) var last: [DisplayInfo] = []
    public private(set) var isStarted: Bool = false

    public init() {}

    /// Seeds `last` from `initial` (when the launch factory already gave the app a display list)
    /// and diffs it against `firstRead` so outputs unplugged, changed, or plugged in between
    /// initial enumeration and watch registration are reported in order (`Removed`, `Changed`, `Added`).
    /// When `initial` is `nil`, `firstRead` becomes the starting snapshot directly (`#2799`).
    public mutating func seedFromFirstRead(
        initial: [DisplayInfo]?,
        firstRead: [DisplayInfo]
    ) -> [DisplayEvent] {
        isStarted = true
        if let initial {
            last = initial
            return applySnapshot(firstRead)
        } else {
            DisplayQueueRegistry.shared.setCachedDisplays(firstRead)
            last = firstRead
            return []
        }
    }

    /// Like `seedFromFirstRead`, but keeps `initial` (or `fallback()`) while `firstRead` is empty.
    public mutating func seedFromOptionalFirstRead(
        initial: [DisplayInfo]?,
        firstRead: [DisplayInfo],
        fallback: () -> [DisplayInfo]
    ) -> [DisplayEvent] {
        if firstRead.isEmpty {
            isStarted = true
            let base = initial ?? fallback()
            DisplayQueueRegistry.shared.setCachedDisplays(base)
            last = base
            return []
        }
        return seedFromFirstRead(initial: initial, firstRead: firstRead)
    }

    /// Compares `current` against the last snapshot, updates the snapshot & cached displays,
    /// and returns ordered change events (empty when unchanged).
    public mutating func applySnapshot(_ current: [DisplayInfo]) -> [DisplayEvent] {
        DisplayQueueRegistry.shared.setCachedDisplays(current)
        let events = diffDisplays(previous: last, current: current)
        last = current
        return events
    }
}

#if os(macOS)
/// Native macOS screen parameter change observer (`window/displays/macos.rs`).
public final class MacDisplayWatch: @unchecked Sendable {
    private let lock = NSLock()
    private let center: NotificationCenter
    private var observer: NSObjectProtocol?
    private var queued = false

    public init(
        notificationCenter: NotificationCenter = .default,
        onChanged: @escaping @Sendable () -> Void
    ) {
        self.center = notificationCenter
        self.observer = notificationCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let shouldFire: Bool = self.lock.withLock {
                if self.queued { return false }
                self.queued = true
                return true
            }
            if shouldFire {
                onChanged()
            }
        }
    }

    public func clearQueued() {
        lock.withLock { queued = false }
    }

    public func stop() {
        let token: NSObjectProtocol? = lock.withLock {
            let t = observer
            observer = nil
            queued = false
            return t
        }
        if let token {
            center.removeObserver(token)
        }
    }

    deinit {
        stop()
    }
}
#endif

#if os(macOS) || os(Linux) || os(Windows)
enum DesktopDisplays {
    /// The bounds match Rune's top-left, physical-pixel desktop coordinates.
    @MainActor
    static func connected() throws -> [DisplayInfo] {
        #if os(macOS)
        return NSScreen.screens.compactMap { screen in
            displayInfo(for: screen)
        }
        #else
        var displays: [DisplayInfo] = []
        let success = withUnsafeMutablePointer(to: &displays) { buffer in
            #if os(Linux)
            rune_linux_displays(buffer, { buffer, id, name, x, y, w, h, scale, primary in
                DesktopDisplays.record(buffer, UInt64(id), name, x, y, w, h, scale, primary)
            }) >= 0
            #else
            rune_win_displays(buffer, { buffer, id, name, x, y, w, h, scale, primary in
                DesktopDisplays.record(buffer, id, name, x, y, w, h, scale, primary)
            }) != 0
            #endif
        }
        guard success else { throw DesktopWindowError("Enumerating connected desktop displays failed") }
        return displays
        #endif
    }

    #if os(macOS)
    @MainActor
    static func displayInfo(for screen: NSScreen) -> DisplayInfo? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let id = CGDirectDisplayID(number.uint32Value)
        let origin = CGDisplayBounds(id).origin
        let scale = Double(screen.backingScaleFactor)
        return DisplayInfo(
            id: RuneDisplayId(native: .macOS(id)),
            name: screen.localizedName,
            position: (Int32((origin.x * scale).rounded()), Int32((origin.y * scale).rounded())),
            size: (
                UInt32((screen.frame.width * scale).rounded()),
                UInt32((screen.frame.height * scale).rounded())
            ),
            scale: scale,
            primary: CGDisplayIsMain(id) != 0
        )
    }

    @MainActor
    static func screen(for displayId: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDirectDisplayID(number.uint32Value) == displayId
        }
    }

    /// Queries the usable work area (`NSScreen.visibleFrame`) in top-down physical desktop pixels.
    @MainActor
    static func workArea(for screen: NSScreen) -> ((Int32, Int32), (UInt32, UInt32)) {
        let primaryHeight = Double(NSScreen.screens.first?.frame.height ?? screen.frame.height)
        let vf = screen.visibleFrame
        return DisplayInfo.macOSVisibleFrameToWorkArea(
            primaryHeight: primaryHeight,
            visibleFrame: [Double(vf.origin.x), Double(vf.origin.y), Double(vf.size.width), Double(vf.size.height)],
            scale: Double(screen.backingScaleFactor)
        )
    }

    /// Queries the usable work area (`NSScreen.visibleFrame`) in top-down physical desktop pixels.
    @MainActor
    static func workArea(for displayId: CGDirectDisplayID) -> ((Int32, Int32), (UInt32, UInt32))? {
        guard let target = screen(for: displayId) else { return nil }
        return workArea(for: target)
    }

    /// Queries whether `displayId` supports wide-gamut Display P3 (`NSScreen.canRepresent(.NSDisplayGamutP3)`).
    @MainActor
    static func wideColor(for displayId: CGDirectDisplayID) -> Bool {
        guard let target = screen(for: displayId) else { return false }
        return target.canRepresent(NSDisplayGamut(rawValue: 2) ?? .sRGB)
    }

    /// Native `CGDisplayBounds` `[x, y, width, height]` in global top-left points.
    static func bounds(for displayId: CGDirectDisplayID) -> [Double] {
        let r = CGDisplayBounds(displayId)
        return [Double(r.origin.x), Double(r.origin.y), Double(r.size.width), Double(r.size.height)]
    }

    /// Resolves the `DisplayInfo` currently occupied by `window` (`WindowHandle::display`, `#2906`).
    @MainActor
    static func display(for window: NSWindow) -> DisplayInfo? {
        guard let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else {
            return nil
        }
        return displayInfo(for: screen)
    }
    #endif

    #if os(Linux) || os(Windows)
    private static func record(_ buffer: UnsafeMutableRawPointer?, _ id: UInt64, _ name: UnsafePointer<CChar>?,
                               _ x: Int32, _ y: Int32, _ w: UInt32, _ h: UInt32, _ scale: Double, _ primary: Int32) {
        let info = DisplayInfo(id: RuneDisplayId(native: .other(id)), name: name.map { String(cString: $0) },
                               position: (x, y), size: (w, h), scale: scale, primary: primary != 0)
        buffer?.assumingMemoryBound(to: [DisplayInfo].self).pointee.append(info)
    }
    #endif
}
#endif
