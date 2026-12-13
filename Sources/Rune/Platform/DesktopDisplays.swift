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
    case synthetic(UInt64)
    case fallback(name: String?, ordinal: Int)
}

private func buildDisplayDiffKeys(_ displays: [DisplayInfo]) -> [DisplayDiffKey] {
    var seenFallback: [String?: Int] = [:]
    return displays.map { display in
        if let native = display.nativeId {
            return .native(native)
        }
        if let raw = display.id?.raw {
            return .synthetic(raw)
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

    private let registry: DisplayQueueRegistry

    public init() { registry = .shared }

    internal init(queue: DisplayQueueRegistry) { registry = queue }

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
            registry.setCachedDisplays(firstRead)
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
            registry.setCachedDisplays(base)
            last = base
            return []
        }
        return seedFromFirstRead(initial: initial, firstRead: firstRead)
    }

    /// Compares `current` against the last snapshot, updates the snapshot & cached displays,
    /// and returns ordered change events (empty when unchanged).
    public mutating func applySnapshot(_ current: [DisplayInfo]) -> [DisplayEvent] {
        registry.setCachedDisplays(current)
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
            rune_linux_native_displays(buffer, { buffer, raw in
                guard let raw, let buffer else { return }
                let d = raw.pointee
                let ordinal = NativeDisplayId.other(UInt64(d.index))
                var aliases = [NativeDisplayId]()
                var native = ordinal
                if d.crtc != 0 {
                    native = .x11Crtc(d.crtc)
                    aliases.append(ordinal)
                    if let outputs = d.outputs, d.output_count > 0 {
                        for index in 0..<Int(d.output_count) { aliases.append(.x11Output(outputs[index])) }
                    }
                } else if d.wayland_global != 0 {
                    native = .wayland(d.wayland_global)
                    aliases.append(ordinal)
                    if let name = d.connector { aliases.append(.wayland(String(cString: name))) }
                }
                var geometry = WaylandOutput.ResolvedOutput(position: (d.x, d.y), size: (d.width, d.height), scale: d.scale)
                if d.wayland_global != 0 {
                    let transform: WaylandOutput.Transform = switch d.transform {
                    case 1: .rotate90
                    case 2: .rotate180
                    case 3: .rotate270
                    case 4: .flipped
                    case 5: .flipped90
                    case 6: .flipped180
                    case 7: .flipped270
                    default: .normal
                    }
                    geometry = WaylandOutput.resolve(raw: .init(
                        mode: (d.mode_width, d.mode_height), transform: transform,
                        geometryPosition: d.has_geometry != 0 ? (d.geometry_x, d.geometry_y) : nil,
                        integerScale: d.integer_scale,
                        logicalPosition: d.has_logical_position != 0 ? (d.logical_x, d.logical_y) : nil,
                        logicalSize: (d.logical_width, d.logical_height)
                    ), fallback: geometry)
                }
                var display = DisplayInfo(id: DisplayId(native: native), name: d.name.map { String(cString: $0) },
                                          position: geometry.position, size: geometry.size,
                                          scale: geometry.scale, primary: d.primary != 0)
                display.alternateNativeIds = aliases
                buffer.assumingMemoryBound(to: [DisplayInfo].self).pointee.append(display)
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

    /// Normalizes a CoreGraphics rotation angle in degrees to `0`, `90`, `180`, or `270`.
    static func normalizedRotationDegrees(_ rawDegrees: Double) -> UInt16 {
        guard rawDegrees.isFinite else { return 0 }
        let rounded = Int(rawDegrees.rounded())
        let modded = ((rounded % 360) + 360) % 360
        return UInt16(modded)
    }

    /// Queries macOS rendering metadata for `screen` (scale, built-in, rotation, physical PPI,
    /// refresh rate, Display P3, EDR headroom, live `AppleFontSmoothing` level, and OLED name heuristic).
    @MainActor
    static func renderingInfo(forScreen screen: NSScreen) -> DisplayRenderingInfo {
        let scale = Double(screen.backingScaleFactor)
        let displayId = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
        let isBuiltIn = displayId.map { CGDisplayIsBuiltin($0) != 0 }
        let rotationDegrees = displayId.map { normalizedRotationDegrees(CGDisplayRotation($0)) } ?? 0
        let friendlyName = screen.localizedName
        // Raw value 2 (`NSDisplayGamutP3`) compiles cleanly across both older (.P3) and newer (.NSDisplayGamutP3) macOS SDKs.
        let supportsWideColor = screen.canRepresent(NSDisplayGamut(rawValue: 2) ?? .sRGB)
        let edrHeadroom = Float(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
        let hdrEnabled = screen.maximumExtendedDynamicRangeColorComponentValue > 1.0
        let refreshHz: Double? = screen.maximumFramesPerSecond > 0 ? Double(screen.maximumFramesPerSecond) : nil

        var ppi: Double? = nil
        if let displayId {
            let mm = CGDisplayScreenSize(displayId)
            let mode = CGDisplayCopyDisplayMode(displayId)
            let pixelW = Double(mode?.pixelWidth ?? Int((screen.frame.width * CGFloat(scale)).rounded()))
            let pixelH = Double(mode?.pixelHeight ?? Int((screen.frame.height * CGFloat(scale)).rounded()))
            if mm.width > 1.0 && mm.height > 1.0 && pixelW > 0 && pixelH > 0 {
                let ppiX = pixelW / (Double(mm.width) / 25.4)
                let ppiY = pixelH / (Double(mm.height) / 25.4)
                ppi = 0.5 * (ppiX + ppiY)
            }
        }

        let panel = DisplayPanelTechnology.infer(
            friendlyName: friendlyName,
            minLuminanceNits: nil,
            isBuiltIn: isBuiltIn,
            edrHeadroom: edrHeadroom
        )
        // CoreGraphics does not expose physical subpixel stripe geometry on macOS;
        // Retina (>= 2x) and OLED panels explicitly report `.none` (grayscale AA),
        // while external 1x non-OLED displays report `.unknown` unless overridden.
        let subpixelLayout: DisplaySubpixelLayout = (panel.isOLED || scale >= 2.0) ? .none : .unknown

        return DisplayRenderingInfo(
            scale: scale,
            subpixelLayout: subpixelLayout,
            panelTechnology: panel,
            rotationDegrees: rotationDegrees,
            refreshHz: refreshHz,
            ppi: ppi,
            isBuiltIn: isBuiltIn,
            supportsWideColor: supportsWideColor,
            edrHeadroom: edrHeadroom,
            hdrEnabled: hdrEnabled,
            osClearTypeEnabled: nil,
            osTextGamma: nil,
            osEnhancedContrast: nil,
            appleFontSmoothingLevel: AppleFontSmoothingPreference.currentLevel(),
            friendlyName: friendlyName
        )
    }

    /// Queries macOS rendering metadata for `displayId` on the main actor.
    @MainActor
    static func renderingInfo(forDisplayId displayId: CGDirectDisplayID) -> DisplayRenderingInfo {
        if let target = screen(for: displayId) {
            return renderingInfo(forScreen: target)
        }
        return renderingInfoOffMain(forDisplayId: displayId)
    }

    /// Thread-safe CoreGraphics-only subset of display rendering metadata when called off the main thread.
    static func renderingInfoOffMain(forDisplayId displayId: CGDirectDisplayID) -> DisplayRenderingInfo {
        let mode = CGDisplayCopyDisplayMode(displayId)
        let bounds = CGDisplayBounds(displayId)
        let scale: Double = {
            if let mode, bounds.width > 0 {
                let s = Double(mode.pixelWidth) / Double(bounds.width)
                return (s.isFinite && s > 0) ? s : 1.0
            }
            return 1.0
        }()
        let isBuiltIn = CGDisplayIsBuiltin(displayId) != 0
        let rotationDegrees = normalizedRotationDegrees(CGDisplayRotation(displayId))
        let refreshHz: Double? = mode.flatMap { $0.refreshRate > 0 ? $0.refreshRate : nil }
        var ppi: Double? = nil
        let mm = CGDisplayScreenSize(displayId)
        if mm.width > 1.0 && mm.height > 1.0, let mode, mode.pixelWidth > 0, mode.pixelHeight > 0 {
            let ppiX = Double(mode.pixelWidth) / (Double(mm.width) / 25.4)
            let ppiY = Double(mode.pixelHeight) / (Double(mm.height) / 25.4)
            ppi = 0.5 * (ppiX + ppiY)
        }
        let subpixelLayout: DisplaySubpixelLayout = scale >= 2.0 ? .none : .unknown
        return DisplayRenderingInfo(
            scale: scale,
            subpixelLayout: subpixelLayout,
            panelTechnology: .unknown,
            rotationDegrees: rotationDegrees,
            refreshHz: refreshHz,
            ppi: ppi,
            isBuiltIn: isBuiltIn,
            supportsWideColor: false,
            edrHeadroom: nil,
            hdrEnabled: nil,
            osClearTypeEnabled: nil,
            osTextGamma: nil,
            osEnhancedContrast: nil,
            appleFontSmoothingLevel: AppleFontSmoothingPreference.currentLevel(),
            friendlyName: nil
        )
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

    #if os(Windows)
    static func convertWindowsRenderingInfo(
        _ raw: RuneWinDisplayRenderingInfo,
        fallbackScale: Double = 1.0,
        fallbackName: String? = nil
    ) -> DisplayRenderingInfo {
        var nameCopy = raw.friendly_name
        let friendlyName: String? = withUnsafePointer(to: &nameCopy) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: nameCopy)) { cstr in
                let decoded = String(cString: cstr).trimmingCharacters(in: .whitespacesAndNewlines)
                return decoded.isEmpty ? fallbackName : decoded
            }
        }
        return DisplayRenderingInfo.fromWindowsRaw(
            scale: (raw.scale.isFinite && raw.scale > 0) ? raw.scale : fallbackScale,
            pixelGeometryCode: raw.pixel_geometry,
            rotationDegrees: raw.rotation_degrees,
            refreshHz: raw.refresh_hz > 0 ? raw.refresh_hz : nil,
            ppi: raw.ppi > 0 ? raw.ppi : nil,
            isBuiltIn: raw.is_built_in < 0 ? nil : (raw.is_built_in != 0),
            supportsWideColor: raw.supports_wide_color > 0,
            hdrEnabled: raw.hdr_enabled < 0 ? nil : (raw.hdr_enabled != 0),
            clearTypeEnabled: raw.cleartype_enabled < 0 ? nil : (raw.cleartype_enabled != 0),
            textGamma: raw.text_gamma > 0 ? raw.text_gamma : nil,
            enhancedContrast: raw.enhanced_contrast >= 0 ? raw.enhanced_contrast : nil,
            minLuminanceNits: raw.min_luminance_nits > 0 ? raw.min_luminance_nits : nil,
            friendlyName: friendlyName
        )
    }

    static func windowsRenderingInfo(
        forMonitor monitor: UInt64,
        fallbackScale: Double = 1.0,
        fallbackName: String? = nil
    ) -> DisplayRenderingInfo {
        var raw = RuneWinDisplayRenderingInfo()
        guard rune_win_display_rendering_info_for_monitor(monitor, &raw) != 0 else {
            return DisplayRenderingInfo(scale: fallbackScale, friendlyName: fallbackName)
        }
        return convertWindowsRenderingInfo(raw, fallbackScale: fallbackScale, fallbackName: fallbackName)
    }

    static func windowsRenderingInfo(
        forWindow window: OpaquePointer,
        fallbackScale: Double = 1.0
    ) -> DisplayRenderingInfo? {
        var raw = RuneWinDisplayRenderingInfo()
        guard rune_win_display_rendering_info(window, &raw) != 0 else { return nil }
        return convertWindowsRenderingInfo(raw, fallbackScale: fallbackScale, fallbackName: nil)
    }
    #endif

    #if os(Windows)
    private static func record(_ buffer: UnsafeMutableRawPointer?, _ id: UInt64, _ name: UnsafePointer<CChar>?,
                               _ x: Int32, _ y: Int32, _ w: UInt32, _ h: UInt32, _ scale: Double, _ primary: Int32) {
        let native = NativeDisplayId.windows(Int(bitPattern: UInt(truncatingIfNeeded: id)))
        var info = DisplayInfo(id: RuneDisplayId(native: native), name: name.map { String(cString: $0) },
                               position: (x, y), size: (w, h), scale: scale, primary: primary != 0)
        info.alternateNativeIds = [.other(id)]
        buffer?.assumingMemoryBound(to: [DisplayInfo].self).pointee.append(info)
    }
    #endif
}
#endif

public extension DisplayInfo {
    /// Queries live hardware & OS text rendering metadata for this display.
    func renderingInfo() -> DisplayRenderingInfo {
        #if os(macOS)
        if case .macOS(let displayId) = nativeId {
            if Thread.isMainThread {
                return MainActor.assumeIsolated {
                    DesktopDisplays.renderingInfo(forDisplayId: displayId)
                }
            }
            return DesktopDisplays.renderingInfoOffMain(forDisplayId: displayId)
        }
        #elseif os(Windows)
        if let rawMonitor = windowsMonitor, rawMonitor != 0 {
            return DesktopDisplays.windowsRenderingInfo(
                forMonitor: rawMonitor,
                fallbackScale: scale,
                fallbackName: name
            )
        }
        #endif
        return DisplayRenderingInfo(
            scale: scale,
            friendlyName: name
        )
    }
}


extension DisplayInfo {
    /// A RECT can span the full signed coordinate range. A reversed edge
    /// describes an empty extent, without changing the monitor origin.
    static func rectToWorkArea(left: Int32, top: Int32, right: Int32, bottom: Int32)
        -> ((Int32, Int32), (UInt32, UInt32)) {
        ((left, top), (UInt32(clamping: Int64(right) - Int64(left)),
                       UInt32(clamping: Int64(bottom) - Int64(top))))
    }
}

#if os(Windows)
extension DisplayInfo {
    private var windowsMonitor: UInt64? {
        switch nativeId {
        case .windows, .other: return nativeId?.raw
        default: return nil
        }
    }

    internal func windowsWorkArea() -> ((Int32, Int32), (UInt32, UInt32))? {
        guard let monitor = windowsMonitor, monitor != 0 else { return nil }
        var area = RuneWinPopupWorkArea()
        guard rune_win_monitor_work_area(monitor, &area) != 0 else { return nil }
        return Self.rectToWorkArea(left: area.left, top: area.top, right: area.right, bottom: area.bottom)
    }
}
#endif


#if os(Linux)
extension DisplayInfo {
    internal func x11WorkArea() -> ((Int32, Int32), (UInt32, UInt32))? {
        switch nativeId {
        case .x11Crtc, .x11Output: break
        default: return nil
        }
        var values = [UInt32](repeating: 0, count: 4)
        guard rune_linux_x11_work_area(&values) != 0 else { return nil }
        let frame = X11WmState.PixelRect(x: position.0, y: position.1, width: size.0, height: size.1)
        guard let work = X11WmState.resolveWorkArea(netWorkarea: values, currentDesktop: nil, monitor: frame) else { return nil }
        return ((work.x, work.y), (work.width, work.height))
    }

    /// Match a GTK monitor by its XRandR output before falling back to the
    /// SDL ordinal. The two toolkits may list the primary monitor differently.
    internal var linuxDisplayIndex: Int32? {
        for id in alternateNativeIds {
            if case .other(let value) = id { return Int32(exactly: value) }
        }
        return nil
    }
}
#endif
