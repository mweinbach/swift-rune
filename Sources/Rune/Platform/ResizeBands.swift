import Foundation

// =============================================================================
// Interior resize bands in Wayland `DecorationMode::Server` (`28d905ac6`):
// `window/spec/resize_edges.rs`, `window/titlebar/linux.rs::{is_no_grab_compositor,
// server_resize_edges}`, `window/titlebar/caption.rs::resize_edges_frame`.
// =============================================================================

/// Controls whether Rune adds interior pointer resize bands inside a window's edges when the
/// Wayland compositor draws server-side decorations (`DecorationMode::Server`)
/// (`rune::ResizeEdges`).
///
/// Interior resize bands are always skipped when the window is full screen, maximized,
/// non-resizable, borderless, or already using Rune's own client-side frame. Unlike Rune's own
/// client-side frame edges, server-decoration resize bands stay outside modal scope so a press
/// near a window edge while a modal is open dismisses the modal instead of resizing.
///
/// Ignored on macOS, Windows, X11, Wayland `DecorationMode::Client`, iOS, Android, and web.
public enum ResizeEdges: Sendable, Equatable, Hashable {
    /// Framework default: enable interior resize bands (including on tiled sides) on Wayland
    /// `DecorationMode::Server` compositors that draw a frame without exterior grab borders
    /// (currently niri, detected via `NIRI_SOCKET` or `XDG_CURRENT_DESKTOP` containing `niri`),
    /// leaving compositors with outer grab handles (KWin, labwc) untouched.
    case auto
    /// Always add interior resize bands on resizable, non-maximized, non-full-screen Wayland
    /// `DecorationMode::Server` windows, regardless of compositor.
    case always
    /// Never add Rune's interior resize bands in `DecorationMode::Server`, for apps that draw
    /// their own `.windowResize()` edges.
    case never

    public static let `default`: ResizeEdges = .auto
}

public extension App {
    /// Controls whether Rune adds interior pointer resize bands inside this window's edges when
    /// the Wayland compositor draws server-side decorations (`App::resize_edges`). Defaults to
    /// `.auto`. Ignored on non-Wayland platforms and in full screen, maximized, or non-resizable
    /// windows.
    func resizeEdges(_ edges: ResizeEdges) -> App<State> {
        var copy = self
        copy.resizeEdgesValue = edges
        return copy
    }
}

public extension AppWindowSpec {
    /// Configure interior resize bands for Wayland `DecorationMode::Server` windows, like
    /// `App.resizeEdges` (`WindowSpec::resize_edges`).
    func resizeEdges(_ edges: ResizeEdges) -> AppWindowSpec<State> {
        var copy = self
        #if os(Windows) || os(Linux) || os(macOS)
        if var builder = copy.desktopBuilder {
            builder.resizeEdgesValue = edges
            copy.desktopBuilder = builder
        }
        #endif
        return copy
    }
}

/// Pure server-decoration resize-band policy and frame builder.
public enum ResizeBands {
    /// The frame wrapped around the view's root (`FRAME_KEY`).
    public static let frameKey = "rune-frame"
    /// Interior resize bands for Wayland `DecorationMode::Server`, kept outside `ModalScope`
    /// (`SERVER_EDGES_KEY`).
    public static let serverEdgesKey = "rune-resize-edges"
    /// A Linux own-frame's resize edges, kept in `ModalScope` (`EDGES_KEY`).
    public static let edgesKey = "rune-frame-edges"

    /// Whether the Wayland compositor draws server-side decorations without exterior grab
    /// borders: currently niri, detected from a non-empty `NIRI_SOCKET` or a `niri` entry in
    /// colon-separated `XDG_CURRENT_DESKTOP`, matched ASCII case-insensitively
    /// (`is_no_grab_compositor`).
    public static func isNoGrabCompositor(niriSocket: String?, xdgCurrentDesktop: String?) -> Bool {
        if let socket = niriSocket, !socket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        guard let desktop = xdgCurrentDesktop else { return false }
        return desktop.split(separator: ":", omittingEmptySubsequences: false).contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "niri"
        }
    }

    /// This session's compositor has no exterior grab borders in `DecorationMode::Server`,
    /// read once from `NIRI_SOCKET` and `XDG_CURRENT_DESKTOP` (`no_grab_compositor`).
    public static let noGrabCompositor: Bool = {
        let env = ProcessInfo.processInfo.environment
        return isNoGrabCompositor(niriSocket: env["NIRI_SOCKET"], xdgCurrentDesktop: env["XDG_CURRENT_DESKTOP"])
    }()

    /// Interior resize bands for a Wayland `DecorationMode::Server` window (`server_resize_edges`):
    /// - `nil`: no server-decoration resize-band frame (non-Wayland, non-server decoration mode,
    ///   borderless, Rune's own CSD frame, `.never`, or `.auto` on a compositor with outer grab
    ///   handles such as KWin or labwc);
    /// - `.all`: bands on all four sides (including tiled sides: tiling compositors such as niri
    ///   accept `xdg_toplevel.resize` on tiled windows);
    /// - `.none`: keep the frame wrapper so view paths stay stable across full-screen and
    ///   maximize transitions, while suppressing bands when full screen, maximized, or
    ///   non-resizable.
    public static func serverResizeEdges(
        policy: ResizeEdges,
        wayland: Bool,
        decorationMode: DecorationMode,
        noGrabCompositor: Bool,
        borderless: Bool,
        ownFrame: Bool,
        window: LinuxTitlebar.WindowState
    ) -> LinuxTitlebar.Sides? {
        guard wayland, !borderless, !ownFrame, decorationMode == .server else { return nil }
        let enabled: Bool
        switch policy {
        case .auto: enabled = noGrabCompositor
        case .always: enabled = true
        case .never: enabled = false
        }
        guard enabled else { return nil }
        let active = window.resizable && !window.maximized && !window.fullScreen
        // Spelled out: a bare `.none` here would be `Optional.none`.
        return active ? LinuxTitlebar.Sides.all : LinuxTitlebar.Sides.none
    }

    /// Wraps the view's root in `frameKey` with interior resize bands (`serverEdgesKey`) over it
    /// (`resize_edges_frame`). Keeping the frame when `sides` is empty keeps element paths stable.
    public static func frame<State>(around root: El<State>, sides: LinuxTitlebar.Sides, zoom: Float, fitHeight: Bool) -> El<State> {
        let content = fitHeight ? root.wFull() : root.wFull().hFull()
        let frame: El<State> = el().key(frameKey).child(content)
        guard sides.any else { return frame }
        return frame.child(edges(key: serverEdgesKey, zoom: zoom, sides: sides))
    }

    /// One band's pin offsets (`left`, `top`, `right`, `bottom`) and fixed width/height.
    public struct Band: Sendable, Equatable {
        public var key: String
        public var edge: ResizeEdge
        public var left: Float?
        public var top: Float?
        public var right: Float?
        public var bottom: Float?
        public var width: Float?
        public var height: Float?
    }

    /// The band inside the window's edges that resizes it (`caption.rs::edges`):
    /// `LinuxTitlebar.edge` window points deep along each of `sides`, and `LinuxTitlebar.corner`
    /// along both sides of a corner for the diagonals where both resize. A side omitted from
    /// `sides` has no band, and the band beside it runs to that end.
    public static func bands(zoom: Float, sides: LinuxTitlebar.Sides) -> [Band] {
        let e = LinuxTitlebar.edge / zoom, c = LinuxTitlebar.corner / zoom
        let near: Float? = 0
        func band(_ key: String, _ edge: ResizeEdge, _ at: [Float?], _ size: (Float?, Float?)) -> Band {
            Band(key: key, edge: edge, left: at[0], top: at[1], right: at[2], bottom: at[3], width: size.0, height: size.1)
        }
        // A corner is two arms, one along each of its sides.
        func arms(_ x: String, _ y: String, _ edge: ResizeEdge, _ at: [Float?]) -> [Band] {
            [band(x, edge, at, (c, e)), band(y, edge, at, (e, c))]
        }
        let nw = sides.top && sides.left, ne = sides.top && sides.right
        let sw = sides.bottom && sides.left, se = sides.bottom && sides.right
        // A side's band stops short of a corner that has arms.
        func inset(_ corner: Bool) -> Float? { corner ? c : 0 }
        var parts: [Band] = []
        if sides.top { parts.append(band("n", .north, [inset(nw), near, inset(ne), nil], (nil, e))) }
        if sides.bottom { parts.append(band("s", .south, [inset(sw), nil, inset(se), near], (nil, e))) }
        if sides.left { parts.append(band("w", .west, [near, inset(nw), nil, inset(sw)], (e, nil))) }
        if sides.right { parts.append(band("e", .east, [nil, inset(ne), near, inset(se)], (e, nil))) }
        if nw { parts += arms("nw-x", "nw-y", .northWest, [near, near, nil, nil]) }
        if ne { parts += arms("ne-x", "ne-y", .northEast, [nil, near, near, nil]) }
        if sw { parts += arms("sw-x", "sw-y", .southWest, [near, nil, nil, near]) }
        if se { parts += arms("se-x", "se-y", .southEast, [nil, nil, near, near]) }
        return parts
    }

    /// The resize-band element under `key`: each band is a `.windowResize()` element so the
    /// pointer shows the resize cursor and a press goes to the compositor.
    public static func edges<State>(key: String, zoom: Float, sides: LinuxTitlebar.Sides) -> El<State> {
        let parts: [El<State>] = bands(zoom: zoom, sides: sides).map { band in
            var part: El<State> = el().key(band.key)
                .pin(top: band.top, right: band.right, bottom: band.bottom, left: band.left)
                .windowResize(band.edge).a11yHidden()
            if let width = band.width { part = part.w(width) }
            if let height = band.height { part = part.h(height) }
            return part
        }
        return el().key(key).dir(.ltr).pin(top: 0, right: 0, bottom: 0, left: 0).children(parts)
    }
}
