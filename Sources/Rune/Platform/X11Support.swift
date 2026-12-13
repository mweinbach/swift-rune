import Foundation

// =============================================================================
// X11 Support (`platform/x11.rs`, `platform/x11/{activation,aspect_ratio,query,
//   window_menu,wm_state,xwayland}.rs`)
// =============================================================================

// MARK: - Shared X11 Window ID & Screen Extraction (`platform/x11.rs::window_ids`, `7ab486a43`)

/// Shared X11 window ID and screen index extractor deduped across `x11/overlay.rs`,
/// `x11/window_menu.rs`, and `x11/wm_state.rs` (`7ab486a43`).
public enum X11WindowIds {
    /// Native window handle variants inspected for an X11 window ID.
    public enum RawWindowHandle: Sendable, Equatable, Hashable {
        case xlib(window: UInt)
        case xcb(window: UInt32)
        case wayland
        case other
    }

    /// Native display handle variants inspected for an X11 screen index.
    public enum RawDisplayHandle: Sendable, Equatable, Hashable {
        case xlib(screen: Int32)
        case xcb(screen: Int32)
        case wayland
        case other
    }

    /// Extracted X11 window ID and optional screen index.
    public struct Resolved: Sendable, Equatable, Hashable {
        public var windowId: UInt32
        public var screen: Int?

        public init(windowId: UInt32, screen: Int?) {
            self.windowId = windowId
            self.screen = screen
        }
    }

    /// Extracts `(windowId, screen)` from raw window/display handles, returning `nil` off X11
    /// or if an Xlib window ID overflows `UInt32` (or an XCB window ID is 0).
    public static func resolve(
        window: RawWindowHandle,
        display: RawDisplayHandle?
    ) -> Resolved? {
        let xwindow: UInt32
        switch window {
        case .xlib(let raw):
            guard let id = UInt32(exactly: raw) else { return nil }
            xwindow = id
        case .xcb(let raw):
            guard raw != 0 else { return nil }
            xwindow = raw
        case .wayland, .other:
            return nil
        }
        let screen: Int?
        switch display {
        case .xlib(let s), .xcb(let s):
            screen = s >= 0 ? Int(s) : nil
        case .wayland, .other, nil:
            screen = nil
        }
        return Resolved(windowId: xwindow, screen: screen)
    }
}

// MARK: - X11 Startup-Notification Activation (`x11/activation.rs`)

/// Focusing an already-open X11 window with a forwarded `DESKTOP_STARTUP_ID` token.
public enum X11Activation {
    /// EWMH `_NET_ACTIVE_WINDOW` `data.l[0]` source indication: `1` = normal application.
    public static let activeWindowSourceApplication: UInt32 = 1

    public enum StartupChunkKind: Sendable, Equatable {
        /// First 20-byte chunk (`_NET_STARTUP_INFO_BEGIN`).
        case begin
        /// Continuation chunk (`_NET_STARTUP_INFO`).
        case `continue`
    }

    /// One 20-byte format-8 `ClientMessage` chunk of a Startup Notification broadcast.
    public struct StartupChunk: Sendable, Equatable {
        public var kind: StartupChunkKind
        public var data: [UInt8]

        public init(kind: StartupChunkKind, data: [UInt8]) {
            self.kind = kind
            self.data = data
        }
    }

    /// Extracts the X server timestamp (`CARD32`) from the `_TIME<timestamp>` suffix of a
    /// `DESKTOP_STARTUP_ID` value.
    public static func parseStartupTimestamp(_ token: String) -> UInt32? {
        guard let range = token.range(of: "_TIME", options: .backwards) else { return nil }
        let suffix = token[range.upperBound...]
        guard !suffix.isEmpty, suffix.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) else {
            return nil
        }
        return UInt32(suffix)
    }

    /// Builds the five 32-bit words (`data.l[0..5]`) of an EWMH `_NET_ACTIVE_WINDOW` `ClientMessage`.
    public static func activeWindowData(token: String) -> [UInt32] {
        let timestamp = parseStartupTimestamp(token) ?? 0
        return [activeWindowSourceApplication, timestamp, 0, 0, 0]
    }

    /// Formats the NUL-terminated UTF-8 payload for a Startup Notification `remove: ID=<escaped>` message.
    public static func removeMessageBytes(token: String) -> [UInt8]? {
        let raw = Array(token.utf8)
        guard !raw.isEmpty, !raw.contains(0) else { return nil }
        let needsQuoting = raw.contains { b in
            b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0B || b == 0x0C || b == 0x0D
                || b == UInt8(ascii: "\"") || b == UInt8(ascii: "\\")
        }
        var out: [UInt8] = Array("remove: ID=".utf8)
        if needsQuoting {
            out.append(UInt8(ascii: "\""))
            for b in raw {
                if b == UInt8(ascii: "\"") || b == UInt8(ascii: "\\") {
                    out.append(UInt8(ascii: "\\"))
                }
                out.append(b)
            }
            out.append(UInt8(ascii: "\""))
        } else {
            out.append(contentsOf: raw)
        }
        out.append(0)
        return out
    }

    /// Splits a `remove: ID=<escaped>` Startup Notification message (including terminating NUL)
    /// into 20-byte format-8 `ClientMessage` chunks, NUL-padding the final chunk.
    public static func removeMessageChunks(token: String) -> [StartupChunk]? {
        guard let bytes = removeMessageBytes(token: token) else { return nil }
        var chunks: [StartupChunk] = []
        var idx = 0
        var chunkIndex = 0
        while idx < bytes.count {
            let end = min(idx + 20, bytes.count)
            var data = [UInt8](repeating: 0, count: 20)
            for i in idx..<end {
                data[i - idx] = bytes[i]
            }
            let kind: StartupChunkKind = (chunkIndex == 0) ? .begin : .continue
            chunks.append(StartupChunk(kind: kind, data: data))
            idx = end
            chunkIndex += 1
        }
        return chunks
    }
}

// MARK: - X11 Aspect Ratio (`x11/aspect_ratio.rs`)

/// X11 `WM_NORMAL_HINTS` `PAspect` integer fraction encoding.
public enum X11AspectRatio {
    public static let maxHintComponent: Int32 = 10_000

    private static func gcd(_ aIn: Int32, _ bIn: Int32) -> Int32 {
        var a = aIn
        var b = bIn
        while b != 0 {
            let r = a % b
            a = b
            b = r
        }
        return max(a, 1)
    }

    /// Encodes a positive finite aspect ratio `(width, height)` into reduced positive `Int32`
    /// `(numerator, denominator)` components within `1...10_000`.
    public static func encode(_ ratio: (Float, Float)) -> (Int32, Int32)? {
        let (w, h) = (Double(ratio.0), Double(ratio.1))
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }

        for mult in [1.0, 10.0, 100.0] {
            let sw = w * mult
            let sh = h * mult
            let rw = sw.rounded()
            let rh = sh.rounded()
            if abs(sw - rw) <= 1e-4 && abs(sh - rh) <= 1e-4 && rw >= 1.0 && rh >= 1.0 {
                if max(rw, rh) <= Double(maxHintComponent) {
                    let nw = Int32(rw)
                    let nh = Int32(rh)
                    let g = gcd(nw, nh)
                    return (nw / g, nh / g)
                }
            }
        }

        let maxV = max(w, h)
        let scale = Double(maxHintComponent) / maxV
        let nw = Int32(min(max((w * scale).rounded(), 1.0), Double(maxHintComponent)))
        let nh = Int32(min(max((h * scale).rounded(), 1.0), Double(maxHintComponent)))
        let g = gcd(nw, nh)
        return (nw / g, nh / g)
    }
}

// MARK: - X11 Shared Query Cache (`x11/query.rs`)

/// Outcome of running one query on a cached X11 connection.
public enum X11QueryOutcome<T: Sendable>: Sendable {
    case answer(T)
    case noAnswer
    case disconnected
}

/// Lazily-opened connection cache with single reconnect-on-disconnect semantics.
public final class X11QueryCache<C: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: C?

    public init() {}

    public func query<T: Sendable>(
        connect: () -> C?,
        run: (C) -> X11QueryOutcome<T>
    ) -> T? {
        lock.lock()
        defer { lock.unlock() }

        let reused = connection != nil
        if !reused {
            connection = connect()
        }
        guard let conn = connection else { return nil }
        switch run(conn) {
        case .answer(let value):
            return value
        case .noAnswer:
            return nil
        case .disconnected:
            connection = nil
            if !reused { return nil }
            connection = connect()
            guard let fresh = connection else { return nil }
            switch run(fresh) {
            case .answer(let value):
                return value
            case .noAnswer:
                return nil
            case .disconnected:
                connection = nil
                return nil
            }
        }
    }
}

// MARK: - X11 Window Menu (`x11/window_menu.rs`)

/// GTK `_GTK_SHOW_WINDOW_MENU` client message encoding and `_NET_SUPPORTED` probe.
public enum X11WindowMenu {
    /// XI2 virtual core pointer device ID (`2`).
    public static let corePointer: UInt32 = 2

    public static func showWindowMenuData(rootX: Int32, rootY: Int32) -> [UInt32] {
        [corePointer, UInt32(bitPattern: rootX), UInt32(bitPattern: rootY), 0, 0]
    }

    public static func advertised(supported: [UInt32], atom: UInt32) -> Bool {
        atom != 0 && supported.contains(atom)
    }
}

// MARK: - X11 Window-Manager State (`x11/wm_state.rs`)

/// Decodes X11 `_NET_FRAME_EXTENTS`, `_GTK_EDGE_CONSTRAINTS`, `_NET_WM_STATE`,
/// `_NET_WM_ALLOWED_ACTIONS`, `_NET_WORKAREA`, and `_NET_SUPPORTED` into `WindowManagerState`.
public enum X11WmState {
    public static let gtkEdgeTopTiled: UInt32 = 1 << 0
    public static let gtkEdgeRightTiled: UInt32 = 1 << 2
    public static let gtkEdgeBottomTiled: UInt32 = 1 << 4
    public static let gtkEdgeLeftTiled: UInt32 = 1 << 6

    private static let workAreaEdgeTolerance: Int32 = 4

    public struct PixelRect: Sendable, Equatable, Hashable {
        public var x: Int32
        public var y: Int32
        public var width: UInt32
        public var height: UInt32

        public init(x: Int32, y: Int32, width: UInt32, height: UInt32) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        public var right: Int32 {
            let w = width <= UInt32(Int32.max) ? Int32(width) : Int32.max
            let (res, overflow) = x.addingReportingOverflow(w)
            return overflow ? Int32.max : res
        }

        public var bottom: Int32 {
            let h = height <= UInt32(Int32.max) ? Int32(height) : Int32.max
            let (res, overflow) = y.addingReportingOverflow(h)
            return overflow ? Int32.max : res
        }

        public func intersect(_ other: PixelRect) -> PixelRect? {
            let x0 = max(x, other.x)
            let y0 = max(y, other.y)
            let x1 = min(right, other.right)
            let y1 = min(bottom, other.bottom)
            guard x1 > x0, y1 > y0 else { return nil }
            return PixelRect(x: x0, y: y0, width: UInt32(x1 - x0), height: UInt32(y1 - y0))
        }
    }

    public struct ActionAtoms: Sendable, Equatable, Hashable {
        public var gtkShowWindowMenu: UInt32
        public var minimize: UInt32
        public var maximizeHorz: UInt32
        public var maximizeVert: UInt32
        public var fullscreen: UInt32
        public var close: UInt32
        public var stateMaximizedHorz: UInt32
        public var stateMaximizedVert: UInt32
        public var stateFullscreen: UInt32

        public init(
            gtkShowWindowMenu: UInt32 = 0,
            minimize: UInt32 = 0,
            maximizeHorz: UInt32 = 0,
            maximizeVert: UInt32 = 0,
            fullscreen: UInt32 = 0,
            close: UInt32 = 0,
            stateMaximizedHorz: UInt32 = 0,
            stateMaximizedVert: UInt32 = 0,
            stateFullscreen: UInt32 = 0
        ) {
            self.gtkShowWindowMenu = gtkShowWindowMenu
            self.minimize = minimize
            self.maximizeHorz = maximizeHorz
            self.maximizeVert = maximizeVert
            self.fullscreen = fullscreen
            self.close = close
            self.stateMaximizedHorz = stateMaximizedHorz
            self.stateMaximizedVert = stateMaximizedVert
            self.stateFullscreen = stateFullscreen
        }
    }

    public struct RawSnapshot: Sendable, Equatable {
        public var frameExtents: [UInt32]?
        public var clientEdgeConstraints: [UInt32]?
        public var frameEdgeConstraints: [UInt32]?
        public var wmState: [UInt32]?
        public var allowedActions: [UInt32]?
        public var netSupported: [UInt32]?
        public var gtkEdgeConstraintsAtom: UInt32
        public var actionAtoms: ActionAtoms
        public var requestedDecorations: Bool
        public var hasWmFrame: Bool
        public var isFullscreen: Bool
        public var previousDecorationMode: DecorationMode
        public var outerRect: PixelRect?
        public var workArea: PixelRect?

        public init(
            frameExtents: [UInt32]? = nil,
            clientEdgeConstraints: [UInt32]? = nil,
            frameEdgeConstraints: [UInt32]? = nil,
            wmState: [UInt32]? = nil,
            allowedActions: [UInt32]? = nil,
            netSupported: [UInt32]? = nil,
            gtkEdgeConstraintsAtom: UInt32 = 0,
            actionAtoms: ActionAtoms = ActionAtoms(),
            requestedDecorations: Bool = false,
            hasWmFrame: Bool = false,
            isFullscreen: Bool = false,
            previousDecorationMode: DecorationMode = .unknown,
            outerRect: PixelRect? = nil,
            workArea: PixelRect? = nil
        ) {
            self.frameExtents = frameExtents
            self.clientEdgeConstraints = clientEdgeConstraints
            self.frameEdgeConstraints = frameEdgeConstraints
            self.wmState = wmState
            self.allowedActions = allowedActions
            self.netSupported = netSupported
            self.gtkEdgeConstraintsAtom = gtkEdgeConstraintsAtom
            self.actionAtoms = actionAtoms
            self.requestedDecorations = requestedDecorations
            self.hasWmFrame = hasWmFrame
            self.isFullscreen = isFullscreen
            self.previousDecorationMode = previousDecorationMode
            self.outerRect = outerRect
            self.workArea = workArea
        }
    }

    public static func decodeFrameExtents(
        extents: [UInt32]?,
        requestedDecorations: Bool,
        wmManaged: Bool,
        hasWmFrame: Bool,
        isFullscreen: Bool,
        previousMode: DecorationMode
    ) -> DecorationMode {
        if isFullscreen {
            if previousMode != .unknown { return previousMode }
            if requestedDecorations && hasWmFrame { return .unknown }
        }
        guard let extents else {
            if !requestedDecorations && wmManaged && !hasWmFrame {
                return .client
            }
            return .unknown
        }
        guard extents.count == 4 else { return .unknown }
        if (extents[0] | extents[1] | extents[2] | extents[3]) != 0 {
            return .server
        } else if requestedDecorations && hasWmFrame && previousMode == .server {
            return .server
        } else {
            return .client
        }
    }

    public static func decodeEdgeConstraints(values: [UInt32]?, advertised: Bool) -> TiledEdges? {
        guard let values else {
            return advertised ? TiledEdges.none : nil
        }
        guard values.count == 1 else { return nil }
        let mask = values[0]
        return TiledEdges(
            top: (mask & gtkEdgeTopTiled) != 0,
            right: (mask & gtkEdgeRightTiled) != 0,
            bottom: (mask & gtkEdgeBottomTiled) != 0,
            left: (mask & gtkEdgeLeftTiled) != 0
        )
    }

    public static func resolveWorkArea(
        netWorkarea: [UInt32]?,
        currentDesktop: UInt32?,
        monitor: PixelRect?
    ) -> PixelRect? {
        let fromProp: PixelRect? = netWorkarea.flatMap { vals in
            guard vals.count >= 4, vals.count % 4 == 0 else { return nil }
            let idx = Int(currentDesktop ?? 0)
            let base = idx * 4
            let sliceStart = (base + 4 <= vals.count) ? base : 0
            guard vals[sliceStart] <= UInt32(Int32.max),
                  vals[sliceStart + 1] <= UInt32(Int32.max)
            else { return nil }
            let x = Int32(vals[sliceStart])
            let y = Int32(vals[sliceStart + 1])
            let w = vals[sliceStart + 2]
            let h = vals[sliceStart + 3]
            return (w > 0 && h > 0) ? PixelRect(x: x, y: y, width: w, height: h) : nil
        }
        switch (monitor, fromProp) {
        case (let m?, let wa?): return m.intersect(wa) ?? m
        case (let m?, nil): return m
        case (nil, let wa?): return wa
        case (nil, nil): return nil
        }
    }

    public static func decodeTiledEdges(_ raw: RawSnapshot, edgesAdvertised: Bool) -> TiledEdges? {
        let rawConstraints = raw.hasWmFrame
            ? (raw.frameEdgeConstraints ?? raw.clientEdgeConstraints)
            : (raw.clientEdgeConstraints ?? raw.frameEdgeConstraints)
        var edges = decodeEdgeConstraints(values: rawConstraints, advertised: edgesAdvertised)

        let hasVert = raw.wmState.map { X11WindowMenu.advertised(supported: $0, atom: raw.actionAtoms.stateMaximizedVert) } ?? false
        let hasHorz = raw.wmState.map { X11WindowMenu.advertised(supported: $0, atom: raw.actionAtoms.stateMaximizedHorz) } ?? false

        if hasVert && hasHorz {
            return TiledEdges(top: true, right: true, bottom: true, left: true)
        }

        if let outer = raw.outerRect, let wa = raw.workArea {
            let tol = workAreaEdgeTolerance
            let tolU = UInt32(tol)
            func touches(_ lhs: Int32, _ rhs: Int32) -> Bool {
                abs(Int64(lhs) - Int64(rhs)) <= Int64(tol)
            }
            if hasVert && !hasHorz && outer.width < (wa.width > tolU ? wa.width - tolU : 0) {
                let touchesLeft = touches(outer.x, wa.x)
                let touchesRight = touches(outer.right, wa.right)
                if touchesLeft || touchesRight {
                    var e = edges ?? .none
                    e.top = true
                    e.bottom = true
                    if touchesLeft { e.left = true }
                    if touchesRight { e.right = true }
                    edges = e
                }
            } else if hasHorz && !hasVert && outer.height < (wa.height > tolU ? wa.height - tolU : 0) {
                let touchesTop = touches(outer.y, wa.y)
                let touchesBottom = touches(outer.bottom, wa.bottom)
                if touchesTop || touchesBottom {
                    var e = edges ?? .none
                    e.left = true
                    e.right = true
                    if touchesTop { e.top = true }
                    if touchesBottom { e.bottom = true }
                    edges = e
                }
            }
        }
        return edges
    }

    public static func decodeAllowedActions(
        allowed: [UInt32]?,
        supported: [UInt32]?,
        atoms: ActionAtoms
    ) -> WindowActions {
        let windowMenu = supported.map { X11WindowMenu.advertised(supported: $0, atom: atoms.gtkShowWindowMenu) }
        guard let allowed else {
            return WindowActions(windowMenu: windowMenu)
        }
        let maxH = X11WindowMenu.advertised(supported: allowed, atom: atoms.maximizeHorz)
        let maxV = X11WindowMenu.advertised(supported: allowed, atom: atoms.maximizeVert)
        return WindowActions(
            windowMenu: windowMenu,
            maximize: maxH && maxV,
            minimize: X11WindowMenu.advertised(supported: allowed, atom: atoms.minimize),
            fullscreen: X11WindowMenu.advertised(supported: allowed, atom: atoms.fullscreen),
            close: X11WindowMenu.advertised(supported: allowed, atom: atoms.close)
        )
    }

    public static func decodeWmState(_ raw: RawSnapshot) -> WindowManagerState {
        let edgesAdvertised = raw.netSupported.map {
            X11WindowMenu.advertised(supported: $0, atom: raw.gtkEdgeConstraintsAtom)
        } ?? false
        let wmManaged = raw.wmState != nil || raw.allowedActions != nil
        let isFullscreen = raw.isFullscreen
            || (raw.wmState.map { X11WindowMenu.advertised(supported: $0, atom: raw.actionAtoms.stateFullscreen) } ?? false)
        return WindowManagerState(
            decorationMode: decodeFrameExtents(
                extents: raw.frameExtents,
                requestedDecorations: raw.requestedDecorations,
                wmManaged: wmManaged,
                hasWmFrame: raw.hasWmFrame,
                isFullscreen: isFullscreen,
                previousMode: raw.previousDecorationMode
            ),
            tiledEdges: decodeTiledEdges(raw, edgesAdvertised: edgesAdvertised),
            actions: decodeAllowedActions(
                allowed: raw.allowedActions,
                supported: raw.netSupported,
                atoms: raw.actionAtoms
            )
        )
    }
}

// MARK: - XWayland RandR Monitor Selection (`x11/xwayland.rs`)

/// Explicit display targeting and RandR monitor resolution for XWayland overlays.
public enum XWaylandMonitorSelection {
    /// Platform display native identity variant used by XWayland selection.
    public enum NativeIdentity: Sendable, Equatable, Hashable {
        case x11Output(UInt32)
        case x11Crtc(UInt32)
        case wayland(String)
        case macOS(UInt32)
        case windows(UInt64)
    }

    public struct RandrMonitor: Sendable, Equatable {
        /// Desktop pixel bounds `[x0, y0, x1, y1]`.
        public var bounds: [Double]
        public var primary: Bool
        public var names: [String]
        public var outputs: [UInt32]
        public var crtcs: [UInt32]

        public init(
            bounds: [Double],
            primary: Bool = false,
            names: [String] = [],
            outputs: [UInt32] = [],
            crtcs: [UInt32] = []
        ) {
            self.bounds = bounds
            self.primary = primary
            self.names = names
            self.outputs = outputs
            self.crtcs = crtcs
        }
    }

    public struct DisplayHint: Sendable, Equatable {
        public var native: NativeIdentity?
        public var name: String?
        public var physicalBounds: [Double]?
        public var logicalBounds: [Double]?

        public init(
            native: NativeIdentity? = nil,
            name: String? = nil,
            physicalBounds: [Double]? = nil,
            logicalBounds: [Double]? = nil
        ) {
            self.native = native
            self.name = name
            self.physicalBounds = physicalBounds
            self.logicalBounds = logicalBounds
        }

        public static func fromGeometry(
            native: NativeIdentity?,
            name: String?,
            position: (Int32, Int32),
            size: (UInt32, UInt32),
            scale: Double
        ) -> DisplayHint {
            let x = Double(position.0)
            let y = Double(position.1)
            let w = Double(size.0)
            let h = Double(size.1)
            let validScale = scale.isFinite && scale > 0
            let phys = [x, y, x + w, y + h]
            let logical: [Double]?
            if case .wayland = native {
                let s = validScale ? scale : 1.0
                logical = [x, y, x + w / s, y + h / s]
            } else {
                logical = validScale ? [x / scale, y / scale, (x + w) / scale, (y + h) / scale] : nil
            }
            return DisplayHint(native: native, name: name, physicalBounds: phys, logicalBounds: logical)
        }
    }

    private static func approxRect(_ a: [Double], _ b: [Double], tol: Double) -> Bool {
        guard a.count == 4, b.count == 4 else { return false }
        for i in 0..<4 where abs(a[i] - b[i]) > tol { return false }
        return true
    }

    private static func uniqueRectMatch(
        monitors: [RandrMonitor],
        target: [Double],
        tol: Double
    ) -> Int? {
        var found: Int?
        for (i, m) in monitors.enumerated() {
            if approxRect(m.bounds, target, tol: tol) {
                if let prev = found {
                    if !approxRect(monitors[prev].bounds, m.bounds, tol: 0.5) {
                        return nil
                    }
                } else {
                    found = i
                }
            }
        }
        return found
    }

    public static func resolveRequestedMonitor(
        monitors: [RandrMonitor],
        hint: DisplayHint,
        xftScale: Float
    ) -> Int? {
        switch hint.native {
        case .x11Output(let output):
            return monitors.firstIndex { $0.outputs.contains(output) }
        case .x11Crtc(let crtc):
            if let idx = monitors.firstIndex(where: { $0.crtcs.contains(crtc) }) {
                return idx
            }
            if monitors.contains(where: { !$0.crtcs.isEmpty })
                || (hint.name == nil && hint.physicalBounds == nil && hint.logicalBounds == nil) {
                return nil
            }
        case .macOS, .windows:
            return nil
        case .wayland, nil:
            break
        }

        if let want = hint.name, !want.isEmpty,
           let idx = monitors.firstIndex(where: { $0.names.contains(want) }) {
            return idx
        }
        if let phys = hint.physicalBounds,
           let idx = uniqueRectMatch(monitors: monitors, target: phys, tol: 2.0) {
            return idx
        }
        if let logical = hint.logicalBounds {
            if let idx = uniqueRectMatch(monitors: monitors, target: logical, tol: 2.0) {
                return idx
            }
            let s = Double(xftScale)
            if s.isFinite && s > 0 {
                let scaled = logical.map { $0 * s }
                if let idx = uniqueRectMatch(monitors: monitors, target: scaled, tol: 2.0) {
                    return idx
                }
            }
        }
        return nil
    }

    public static func selectMonitor(
        monitors: [RandrMonitor],
        hint: DisplayHint?,
        pointer: (Double, Double)?,
        xftScale: Float
    ) -> Int? {
        let bounds = monitors.map(\.bounds)
        let primary = monitors.firstIndex(where: \.primary)
        let requested = hint.flatMap { resolveRequestedMonitor(monitors: monitors, hint: $0, xftScale: xftScale) }
        return OverlayGeometry.chooseDisplay(
            bounds: bounds,
            primary: primary,
            requested: requested,
            pointer: pointer
        )
    }

    /// Parses desktop scale (`dpi / 96`, clamped to `1.0...4.0`) from an X11 `RESOURCE_MANAGER`
    /// string's `Xft.dpi:` entry, returning `1.0` when unset, unparsable, NaN, infinite, or `<= 0`
    /// (`platform/x11/xwayland.rs::parse_xft_scale`, `5a3d1d898`).
    public static func parseXftScale(_ resources: String) -> Float {
        var parsedDpi: Float?
        for line in resources.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard line.hasPrefix("Xft.dpi:") else { continue }
            let raw = line.dropFirst("Xft.dpi:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Float(raw) {
                parsedDpi = value
                break
            }
        }
        guard let dpi = parsedDpi, dpi.isFinite, dpi > 0.0 else {
            return 1.0
        }
        return min(max(dpi / 96.0, 1.0), 4.0)
    }
}

// MARK: - XWayland Overlay Sizing (`52f087ad5`: `x11/xwayland.rs`, `overlay/xwayland.rs`, `overlay/placement.rs`)

/// Sizes an XWayland overlay's viewport, GPU surface, and pointer bounds to the X11 window's
/// actual logical dimensions (`size / scale`), which on fractional Wayland scales (GNOME at 125%)
/// differ from the integer `wl_output` scale.
///
/// swift-rune's Linux overlay host is GTK-based and already lays out in GTK's logical points, so
/// these pure helpers mirror upstream for parity and tests; no SDL/winit XWayland swapchain exists.
public enum XWaylandOverlaySizing {
    private static func sane(_ scale: Float) -> Float { scale.isFinite && scale > 0 ? scale : 1 }

    /// Logical size in points for an XWayland window of `size` pixels at `scale`
    /// (`x11/xwayland.rs::logical_size`). Degenerate scales fall back to `1.0`.
    public static func logicalSize(_ size: (UInt16, UInt16), scale: Float) -> Vec2 {
        let s = sane(scale)
        return Vec2(Float(size.0) / s, Float(size.1) / s)
    }

    /// Logical `(width, height)` in points from a physical pixel `size` and display `scale`
    /// (`overlay/placement.rs::logical_area_from`).
    public static func logicalArea(_ size: (UInt32, UInt32), scale: Double) -> Vec2 {
        let s = scale.isFinite && scale > 0 ? scale : 1
        return Vec2(Float(Double(size.0) / s), Float(Double(size.1) / s))
    }

    /// An XWayland overlay window's `(x, y, width, height)` in X11 pixels inside a RandR monitor
    /// with pixel bounds `[x0, y0, x1, y1]` at desktop `scale` (`x11/xwayland.rs::monitor_window_rect`).
    public static func monitorWindowRect(
        bounds: [Double],
        at: OverlayGeometry.Placement,
        placement: OverlayPlacement?,
        sizing: ContentSizing,
        scale: Float
    ) -> (x: Int16, y: Int16, width: UInt16, height: UInt16) {
        monitorWindowRect(bounds: bounds, at: at, placement: placement, sizing: sizing,
                          scale: scale, pointer: nil, policy: .clamp)
    }

    /// Match XWayland's signed window origin and unsigned extent. The
    /// pointer sample is in logical points relative to this monitor.
    public static func monitorWindowRect(
        bounds: [Double],
        at: OverlayGeometry.Placement,
        placement: OverlayPlacement?,
        sizing: ContentSizing,
        scale: Float,
        pointer: (Float, Float)?,
        policy: PointerEdgePolicy = .clamp
    ) -> (x: Int16, y: Int16, width: UInt16, height: UInt16) {
        let s = sane(scale)
        let monW = Float(max(bounds[2] - bounds[0], 1)), monH = Float(max(bounds[3] - bounds[1], 1))
        let r = OverlayGeometry.localRectForPointer(at: at, placement: placement,
            area: Vec2(monW / s, monH / s), sizing: sizing, pointer: pointer, policy: policy)
        func px(_ v: Float) -> Float { (v * s).rounded() }
        func coord(_ v: Float) -> Int16 { Int16(min(max(v, Float(Int16.min)), Float(Int16.max))) }
        func size(_ v: Float) -> UInt16 { UInt16(min(max(px(v), 1), Float(UInt16.max))) }
        return (coord(Float(bounds[0]) + px(r[0])), coord(Float(bounds[1]) + px(r[1])), size(r[2]), size(r[3]))
    }

    /// Swapchain pixel size for a logical `size` at `scale`, each axis clamped to `1...maxDim`
    /// (`overlay/surface.rs::overlay_rescale_size`).
    public static func rescaleSize(_ size: Vec2, scale: Float, maxDim: UInt32) -> (UInt32, UInt32) {
        let limit = max(maxDim, 1)
        func clamp(_ v: Float) -> UInt32 {
            let scaled = max((v * scale).rounded(), 1)
            guard scaled.isFinite, scaled < Float(UInt32.max) else { return limit }
            return min(max(UInt32(scaled), 1), limit)
        }
        return (clamp(size.x), clamp(size.y))
    }

    /// Whether a live XWayland overlay's configured swapchain, layout viewport, or live scale
    /// differs from the X11 window's actual logical size `actual` at `scale`
    /// (`overlay/xwayland.rs::xwayland_needs_rescale`).
    public static func needsRescale(
        configuredPx: (UInt32, UInt32),
        viewport: Vec2,
        liveScale: Float,
        actual: Vec2,
        scale: Float,
        maxDim: UInt32
    ) -> Bool {
        let want = rescaleSize(actual, scale: scale, maxDim: maxDim)
        return configuredPx != want || viewport != actual || abs(liveScale - scale) >= Float.ulpOfOne
    }
}
