// crates/rune/src/window/placement/visibility.rs
import RuneMotion
#if os(Linux)
import CRuneLinux
#elseif os(Windows)
import CRuneWin32
#endif

/// A saved position is usable only if enough of the window's top edge can
/// still be grabbed on a single display. macOS uses one point-based desktop.
/// Other platforms use pixels and each candidate display's scale.
enum WindowPlacementVisibility {
    private static func scale(_ value: Double) -> Double {
        value.isFinite && value > 0 ? value : 1
    }

    struct Rect {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var valid: Bool {
            x.isFinite && y.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
                && (x + width).isFinite && (y + height).isFinite
        }

        func overlaps(_ other: Self, scale: Double, fullScreen: Bool) -> Bool {
            guard valid && other.valid else { return false }
            let strip = fullScreen ? height : min(height, 32 * scale)
            let w = min(x + width, other.x + other.width) - max(x, other.x)
            let h = min(y + strip, other.y + other.height) - max(y, other.y)
            return w >= min(width, 64 * scale) && h >= min(strip, 16 * scale)
        }
    }

    struct Display {
        let bounds: Rect
        let workArea: Rect
        let scale: Double

        init(_ display: DisplayInfo, macOS: Bool, workArea: ((Int32, Int32), (UInt32, UInt32))? = nil) {
            let backing = WindowPlacementVisibility.scale(display.scale)
            let divisor = macOS ? backing : 1
            func rect(_ area: ((Int32, Int32), (UInt32, UInt32))) -> Rect {
                Rect(x: Double(area.0.0) / divisor, y: Double(area.0.1) / divisor,
                     width: Double(area.1.0) / divisor, height: Double(area.1.1) / divisor)
            }
            bounds = rect((display.position, display.size))
            self.workArea = rect(workArea ?? display.workArea())
            self.scale = backing
        }
    }

    static func filter(_ position: RestoredWindowPosition?, size: RestoredWindowSize?, fullScreen: Bool,
                       macOS: Bool, displays: [Display], fallbackScale: Double) -> RestoredWindowPosition? {
        guard let position else { return nil }
        let fallback = scale(fallbackScale)
        let (x, y): (Double, Double)
        switch position {
        case .physical(let px, let py):
            let divisor = macOS ? fallback : 1
            (x, y) = (Double(px) / divisor, Double(py) / divisor)
        case .logical(let lx, let ly):
            let factor = macOS ? 1 : fallback
            (x, y) = (lx * factor, ly * factor)
        }
        guard x.isFinite && y.isFinite else { return nil }
        for display in displays {
            let factor = macOS ? 1 : display.scale
            let (width, height): (Double, Double)
            switch size {
            case .physical(let w, let h):
                let divisor = macOS ? fallback : 1
                (width, height) = (Double(w) / divisor, Double(h) / divisor)
            case .logical(let w, let h):
                (width, height) = (Double(w) * factor, Double(h) * factor)
            case nil:
                (width, height) = (1, 1)
            }
            let valid = width > 0 && height > 0 && width.isFinite && height.isFinite
            let frame = Rect(x: x, y: y, width: valid ? width : 1, height: valid ? height : 1)
            let target = fullScreen || !display.workArea.valid ? display.bounds : display.workArea
            if frame.overlaps(target, scale: factor, fullScreen: fullScreen) { return position }
        }
        return nil
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @MainActor
    private static func area(_ screen: DisplayInfo, macOS: Bool) -> Display {
        #if os(Linux) || os(Windows)
        let x = Int32(clamping: Int64(screen.position.0) + Int64(screen.size.0 / 2))
        let y = Int32(clamping: Int64(screen.position.1) + Int64(screen.size.1 / 2))
        #if os(Windows)
        var area = RuneWinPopupWorkArea()
        let found = rune_win_panel_work_area(x, y, &area) != 0
        #else
        var area = RuneLinuxPopupWorkArea()
        let found = rune_linux_popup_work_area(x, y, &area)
        #endif
        if found, area.right > area.left, area.bottom > area.top {
            let size = (UInt32(Int64(area.right) - Int64(area.left)), UInt32(Int64(area.bottom) - Int64(area.top)))
            return Display(screen, macOS: macOS, workArea: ((area.left, area.top), size))
        }
        #endif
        return Display(screen, macOS: macOS)
    }

    @MainActor
    static func restoredOrigin(_ position: RestoredWindowPosition?, size: RestoredWindowSize?,
                               fullScreen: Bool, macOS: Bool) -> RestoredWindowPosition? {
        guard position != nil else { return nil }
        let screens = (try? DesktopDisplays.connected()) ?? []
        let fallback = screens.first(where: \.primary)?.scale ?? screens.first?.scale ?? 1
        return filter(position, size: size, fullScreen: fullScreen, macOS: macOS,
                      displays: screens.map { area($0, macOS: macOS) }, fallbackScale: fallback)
    }
    #endif
}

#if os(macOS)
extension AppWindowPlacementConfig {
    @MainActor
    func visibleMacOSBounds(options: WindowOptions, fallback: Vec2, fullScreen: Bool)
        -> (position: RestoredWindowPosition?, size: RestoredWindowSize?) {
        let bounds = macOSBounds(options: options)
        guard case .restored = creationPlacement, options.position == nil else { return bounds }
        let position = WindowPlacementVisibility.restoredOrigin(
            bounds.position, size: bounds.size ?? .logical(fallback.x, fallback.y),
            fullScreen: fullScreen, macOS: true
        )
        return (position, bounds.size)
    }
}
#endif
