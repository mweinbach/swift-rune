// crates/rune/src/window/spec/display.rs
import RuneMotion
#if os(macOS)
import CoreGraphics
#elseif os(Windows)
import CRuneWin32
#elseif os(Linux) && canImport(CRuneLinux)
import CRuneLinux
#endif

/// Snapshot the producer's pointer at the time of the request. A native
/// host consumes it when draining the queue, while virtual desktops resolve
/// the original DisplayTarget using their own pointer and display list.
enum WindowPlacementSample: Sendable, Equatable {
    case point(Int32, Int32)
    case display(DisplayTarget)

    static func capture(_ requested: DisplayTarget?) -> Self? {
        guard requested == .underPointer else { return nil }
        #if os(macOS)
        if let event = CGEvent(source: nil) {
            var display: CGDirectDisplayID = 0
            var count: UInt32 = 0
            if CGGetDisplaysWithPoint(event.location, 1, &display, &count) == .success && count > 0 {
                return .display(.native(.macOS(display)))
            }
        }
        return .display(.primary)
        #elseif os(Windows)
        var x: Int32 = 0, y: Int32 = 0
        return rune_win_overlay_pointer(&x, &y) != 0 ? .point(x, y) : .display(.primary)
        #elseif os(Linux) && canImport(CRuneLinux)
        var x: Int32 = 0, y: Int32 = 0
        return rune_linux_sample_placement_pointer(&x, &y) != 0 ? .point(x, y) : .display(.primary)
        #else
        return nil
        #endif
    }
}

extension PlaceRequest {
    var placementSize: Vec2? {
        guard let size, size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0 else { return nil }
        return size
    }

    var nativeTarget: DisplayTarget? {
        if case let .display(target) = pointerSample { return target }
        return display
    }
}

extension WindowPlacementPolicy {
    /// Resolve aliases and sampled physical coordinates against the current
    /// monitor list. A monitor may have disappeared since the request.
    static func monitor(_ target: DisplayTarget, among displays: [DisplayInfo],
                        pointer: (Int32, Int32)?) -> DisplayInfo? {
        let match: DisplayInfo?
        switch target {
        case .primary: match = nil
        case .index(let index): match = displays.indices.contains(index) ? displays[index] : nil
        case .named(let name): match = displays.first { $0.name == name }
        case .id(let id): match = displays.first { $0.matches(id) }
        case .native(let id): match = displays.first { $0.matches(id) }
        case .underPointer:
            match = pointer.flatMap { x, y in
                displays.first { screen in
                    let dx = Int64(x) - Int64(screen.position.0)
                    let dy = Int64(y) - Int64(screen.position.1)
                    return dx >= 0 && dy >= 0 && dx < screen.size.0 && dy < screen.size.1
                }
            }
        }
        return match ?? displays.first(where: \.primary) ?? displays.first
    }

    /// An explicit placement uses monitor-local points and a physical
    /// desktop origin. The old window's DPI plays no part in this conversion.
    static func displayFrame(_ placement: OverlayPlacement, size: Vec2, display: DisplayInfo,
                             pointer: (Int32, Int32)?) -> (origin: (Int32, Int32), size: (Float, Float))? {
        let scale = WindowFrame.sanitizeScale(display.scale)
        let bounds = (display.position, display.size)
        let localPointer = OverlayGeometry.pointerInWorkArea(
            display: bounds, workArea: bounds, scale: scale, pointer: pointer)
        let area = Vec2(Float(Double(display.size.0) / scale), Float(Double(display.size.1) / scale))
        let rect = OverlayGeometry.localRectWithPointer(
            at: OverlayGeometry.Placement(size: size), placement: placement, area: area, pointer: localPointer)
        guard rect.allSatisfy(\.isFinite), rect[2] > 0, rect[3] > 0 else { return nil }
        func origin(_ base: Int32, _ local: Float) -> Int32 {
            let physical = Double(base) + (Double(local) * scale).rounded()
            return Int32(max(Double(Int32.min), min(Double(Int32.max), physical)))
        }
        return ((origin(display.position.0, rect[0]), origin(display.position.1, rect[1])), (rect[2], rect[3]))
    }
}
