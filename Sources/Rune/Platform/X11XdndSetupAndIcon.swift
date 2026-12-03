import Foundation

// =============================================================================
// X11 XDND drag-preview icon preparation (`drag_source/icon.rs`, upstream
// f173f448f) and source-window / grab setup contract (`drag_source/setup.rs`,
// upstream 0f36ed7d3).
// =============================================================================

// MARK: - Icon (`drag_source/icon.rs`)

/// Pure X11 floating drag-preview pixel conversion, hotspot scaling, visual selection, and
/// override-redirect window placement math. The live window itself is GTK-driven in
/// `CRuneDesktopServices/x11_drag.c`.
public enum X11XdndIcon {
    /// Hard pixel dimension cap for an X11 floating drag preview window.
    public static let maxIconDim: UInt32 = 2048
    /// Hard decoded byte cap for an X11 drag preview window (16 MiB).
    public static let maxIconBytes: Int = 16 * 1024 * 1024
    /// `PutImage` request header size reserved when banding uploads.
    public static let putImageHeader: Int = 24

    /// Decoded premultiplied BGRA8 icon ready for a 32-bit ARGB (or 24-bit BGRX) X11 pixmap.
    public struct PreparedIcon: Sendable, Equatable {
        public var width: UInt16
        public var height: UInt16
        /// Premultiplied B, G, R, A pixels in LSB-first X11 ZPixmap order.
        public var bgraPremul: [UInt8]
        /// Pointer hotspot offset in physical pixels from the icon's top-left corner.
        public var hotspot: (x: Int16, y: Int16)

        public static func == (lhs: PreparedIcon, rhs: PreparedIcon) -> Bool {
            lhs.width == rhs.width && lhs.height == rhs.height && lhs.bgraPremul == rhs.bgraPremul
                && lhs.hotspot.x == rhs.hotspot.x && lhs.hotspot.y == rhs.hotspot.y
        }
    }

    /// Converts straight RGBA8 pixels to premultiplied BGRA8 (X11 32-bit TrueColor LSB-first).
    public static func rgbaToPremultipliedBGRA(_ rgba: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(rgba.count)
        var i = 0
        let count = (rgba.count / 4) * 4
        while i < count {
            let a = UInt16(rgba[i + 3])
            let r = UInt8((UInt16(rgba[i]) * a + 127) / 255)
            let g = UInt8((UInt16(rgba[i + 1]) * a + 127) / 255)
            let b = UInt8((UInt16(rgba[i + 2]) * a + 127) / 255)
            out.append(contentsOf: [b, g, r, rgba[i + 3]])
            i += 4
        }
        return out
    }

    /// Prepares `image` (already decoded RGBA) with its physical hotspot offset, or `nil` when
    /// empty, oversized, or inconsistent.
    public static func prepare(image: DragImage, bounds: MotionRect, press: Vec2, windowScale: Float) -> PreparedIcon? {
        let w = image.width
        let h = image.height
        if w == 0 || h == 0 || w > maxIconDim || h > maxIconDim { return nil }
        let byteLen = Int(w) * Int(h) * 4
        if byteLen > maxIconBytes || image.rgba.count < byteLen { return nil }
        let scale: Float = (windowScale.isFinite && windowScale > 0) ? windowScale : 1
        let fw = Float(w)
        let fh = Float(h)
        // Rust `f32::round().clamp(0, hi) as i16` (NaN saturates to 0).
        func px(_ v: Float, _ hi: Float) -> Int16 {
            let r = v.rounded()
            return r.isNaN ? 0 : Int16(min(max(r, 0), hi))
        }
        let hotspot: (Int16, Int16)
        if let pt = image.hotspotPoint {
            hotspot = (px(pt.x * scale, fw), px(pt.y * scale, fh))
        } else {
            let frame = image.frame(bounds: bounds, press: press, natural: Vec2(fw / scale, fh / scale))
            hotspot = (
                px(((press.x - frame.left) / max(frame.width, 1)) * fw, fw),
                px(((press.y - frame.top) / max(frame.height, 1)) * fh, fh)
            )
        }
        return PreparedIcon(
            width: UInt16(w),
            height: UInt16(h),
            bgraPremul: rgbaToPremultipliedBGRA(Array(image.rgba.prefix(byteLen))),
            hotspot: hotspot
        )
    }

    /// Pure X11 visual entry for picking a 32-bit ARGB or 24-bit BGRX visual.
    public struct VisualCandidate: Sendable, Equatable {
        public var visualId: UInt32
        public var depth: UInt8
        public var trueColor: Bool
        public var rgbMasks: (UInt32, UInt32, UInt32)

        public init(visualId: UInt32, depth: UInt8, trueColor: Bool, rgbMasks: (UInt32, UInt32, UInt32)) {
            self.visualId = visualId
            self.depth = depth
            self.trueColor = trueColor
            self.rgbMasks = rgbMasks
        }

        public static func == (lhs: VisualCandidate, rhs: VisualCandidate) -> Bool {
            lhs.visualId == rhs.visualId && lhs.depth == rhs.depth && lhs.trueColor == rhs.trueColor
                && lhs.rgbMasks == rhs.rgbMasks
        }

        var standardMasks: Bool { rgbMasks == (0x00FF_0000, 0x0000_FF00, 0x0000_00FF) }
    }

    /// Picks a 32-bit ARGB TrueColor visual when available, otherwise the 24-bit TrueColor root
    /// visual with standard RGB masks. `nil` on MSB-first servers.
    public static func chooseDragVisual(lsbFirst: Bool, visuals: [VisualCandidate], rootVisual: UInt32) -> (visualId: UInt32, depth: UInt8)? {
        guard lsbFirst else { return nil }
        if let argb = visuals.first(where: { $0.depth == 32 && $0.trueColor && $0.standardMasks }) {
            return (visualId: argb.visualId, depth: 32)
        }
        return visuals
            .first(where: { $0.visualId == rootVisual && $0.depth == 24 && $0.trueColor && $0.standardMasks })
            .map { (visualId: $0.visualId, depth: UInt8(24)) }
    }

    /// Initial override-redirect window origin (`root - hotspot`, saturating `i16`).
    public static func windowOrigin(rootX: Int16, rootY: Int16, hotspot: (x: Int16, y: Int16)) -> (x: Int16, y: Int16) {
        func satSub(_ a: Int16, _ b: Int16) -> Int16 {
            Int16(clamping: Int32(a) - Int32(b))
        }
        return (satSub(rootX, hotspot.x), satSub(rootY, hotspot.y))
    }

    /// Window position on pointer motion (`DragIconWindow::move_to`, unclamped `i32`).
    public static func movePosition(rootX: Int16, rootY: Int16, hotspot: (x: Int16, y: Int16)) -> (x: Int32, y: Int32) {
        (Int32(rootX) - Int32(hotspot.x), Int32(rootY) - Int32(hotspot.y))
    }

    /// Row bands `(rowY, rows)` for uploading the icon via `PutImage` within the server's
    /// maximum request size. Empty when a single row exceeds the request budget.
    public static func putImageBands(width: UInt16, height: UInt16, maximumRequestBytes: Int) -> [(rowY: UInt16, rows: UInt16)] {
        let most = max(maximumRequestBytes - putImageHeader, 0)
        let stride = Int(width) * 4
        var bands: [(rowY: UInt16, rows: UInt16)] = []
        var rowY: UInt16 = 0
        while rowY < height && stride > 0 && stride <= most {
            let rows = min(max(UInt16(truncatingIfNeeded: most / stride), 1), height - rowY)
            bands.append((rowY: rowY, rows: rows))
            rowY += rows
        }
        return bands
    }
}

// MARK: - Setup (`drag_source/setup.rs`)

/// Cross-platform X11 XDND drag-source window and pointer/keyboard grab setup contract.
///
/// X11 rejects `GrabPointer` / `GrabKeyboard` with `NotViewable` unless the grab window is
/// mapped. The ordered acquisition and rollback logic lives here so tests verify the grab
/// target, viewability ordering, and failure cleanup without a live X server.
public enum X11XdndSetup {
    /// Geometry and class of the dedicated X11 XDND source/grab window.
    ///
    /// An off-screen `InputOnly` override-redirect child of root has no pixels yet becomes
    /// viewable synchronously on `MapWindow`, satisfying the grab viewability requirement
    /// without flashing a window or interfering with drop-target hit testing.
    public struct SourceWindowSpec: Sendable, Equatable, Hashable {
        public var x: Int16
        public var y: Int16
        public var width: UInt16
        public var height: UInt16
        public var inputOnly: Bool
        public var overrideRedirect: Bool

        public init(x: Int16, y: Int16, width: UInt16, height: UInt16, inputOnly: Bool, overrideRedirect: Bool) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.inputOnly = inputOnly
            self.overrideRedirect = overrideRedirect
        }
    }

    /// Spec used for the XDND source window created by `acquireDragSession`
    /// (`InputOnly`, depth 0, visual 0, at `-100,-100`, `1x1`).
    public static let sourceWindowSpec = SourceWindowSpec(
        x: -100, y: -100, width: 1, height: 1, inputOnly: true, overrideRedirect: true
    )

    /// Source-window event mask: `PropertyChange | KeyPress | KeyRelease`.
    public static let sourceWindowEventMask: UInt32 = (1 << 22) | (1 << 0) | (1 << 1)
    /// Pointer grab event mask: `PointerMotion | ButtonRelease | ButtonPress`.
    public static let pointerGrabEventMask: UInt32 = (1 << 6) | (1 << 3) | (1 << 2)

    /// Outcome of an X11 `GrabPointer` request.
    public enum PointerGrabOutcome: Sendable, Equatable, Hashable {
        case success
        case notViewable
        case alreadyGrabbed
        case other

        /// Maps an X11 `GrabStatus` code (`Success=0, AlreadyGrabbed=1, NotViewable=3`).
        public init(grabStatus: UInt8?) {
            switch grabStatus {
            case 0: self = .success
            case 1: self = .alreadyGrabbed
            case 3: self = .notViewable
            default: self = .other
            }
        }
    }

    /// Live window, server timestamp, and initial pointer snapshot returned by `acquireDragSession`.
    public struct AcquiredDragWindow: Sendable, Equatable {
        public var sourceWindow: UInt32
        public var timestamp: UInt32
        public var initialPointer: (x: Int16, y: Int16, mods: Mods)

        public init(sourceWindow: UInt32, timestamp: UInt32, initialPointer: (x: Int16, y: Int16, mods: Mods)) {
            self.sourceWindow = sourceWindow
            self.timestamp = timestamp
            self.initialPointer = initialPointer
        }

        public static func == (lhs: AcquiredDragWindow, rhs: AcquiredDragWindow) -> Bool {
            lhs.sourceWindow == rhs.sourceWindow && lhs.timestamp == rhs.timestamp
                && lhs.initialPointer.x == rhs.initialPointer.x && lhs.initialPointer.y == rhs.initialPointer.y
                && lhs.initialPointer.mods == rhs.initialPointer.mods
        }
    }

    /// Root pointer snapshot: position, modifiers, and whether primary button 1 is pressed.
    public struct PointerQuery: Sendable, Equatable {
        public var rootX: Int16
        public var rootY: Int16
        public var mods: Mods
        public var button1Down: Bool

        public init(rootX: Int16, rootY: Int16, mods: Mods, button1Down: Bool) {
            self.rootX = rootX
            self.rootY = rootY
            self.mods = mods
            self.button1Down = button1Down
        }
    }

    /// Creates, maps, and acquires the X11 XDND source window plus pointer/keyboard grabs.
    ///
    /// Rolls back grabs and destroys the source window on any failure or early button release.
    public static func acquireDragSession<Ops: X11XdndGrabSessionOps>(_ ops: inout Ops) -> AcquiredDragWindow? {
        guard let sourceWindow = ops.createSourceWindow(sourceWindowSpec) else { return nil }
        ops.writeXdndProperties(sourceWindow: sourceWindow)
        let timestamp = ops.acquireTimestamp(sourceWindow: sourceWindow)
        if !ops.claimSelection(sourceWindow: sourceWindow, timestamp: timestamp) {
            ops.destroySourceWindow(sourceWindow)
            return nil
        }
        if !ops.mapSourceWindow(sourceWindow) {
            ops.destroySourceWindow(sourceWindow)
            return nil
        }
        ops.ungrabOriginPointer()
        if ops.grabPointer(grabWindow: sourceWindow) != .success {
            ops.destroySourceWindow(sourceWindow)
            return nil
        }
        ops.grabKeyboard(grabWindow: sourceWindow)
        guard let pointer = ops.queryRootPointer() else {
            ops.ungrabInput()
            ops.destroySourceWindow(sourceWindow)
            return nil
        }
        if !pointer.button1Down {
            ops.ungrabInput()
            ops.destroySourceWindow(sourceWindow)
            return nil
        }
        return AcquiredDragWindow(
            sourceWindow: sourceWindow,
            timestamp: timestamp,
            initialPointer: (pointer.rootX, pointer.rootY, pointer.mods)
        )
    }
}

/// Server operations invoked in order by `X11XdndSetup.acquireDragSession` (`GrabSessionOps`).
public protocol X11XdndGrabSessionOps {
    /// Creates the dedicated off-screen XDND source window with `spec`.
    mutating func createSourceWindow(_ spec: X11XdndSetup.SourceWindowSpec) -> UInt32?
    /// Writes `XdndTypeList`, `XdndActionList`, and `XdndActionDescription` onto the source window.
    mutating func writeXdndProperties(sourceWindow: UInt32)
    /// Acquires an X server timestamp via `PropertyNotify` on the source window.
    mutating func acquireTimestamp(sourceWindow: UInt32) -> UInt32
    /// Claims `XdndSelection` ownership and verifies it per ICCCM.
    mutating func claimSelection(sourceWindow: UInt32, timestamp: UInt32) -> Bool
    /// Maps the source window so it becomes viewable before grabbing pointer and keyboard.
    mutating func mapSourceWindow(_ sourceWindow: UInt32) -> Bool
    /// Releases the toolkit's implicit `ButtonPress` pointer grab before our grabs.
    mutating func ungrabOriginPointer()
    /// Grabs the pointer on `grabWindow`, which must already be mapped and viewable.
    mutating func grabPointer(grabWindow: UInt32) -> X11XdndSetup.PointerGrabOutcome
    /// Best-effort keyboard grab for Escape cancellation and modifier updates.
    mutating func grabKeyboard(grabWindow: UInt32)
    /// Queries root pointer position, modifier state, and button 1.
    mutating func queryRootPointer() -> X11XdndSetup.PointerQuery?
    /// Releases active pointer and keyboard grabs.
    mutating func ungrabInput()
    /// Unmaps and destroys the source window and flushes the connection.
    mutating func destroySourceWindow(_ sourceWindow: UInt32)
}
