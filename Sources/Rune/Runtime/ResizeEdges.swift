// Interior resize bands for Wayland `DecorationMode::Server` windows (upstream 28d905ac6:
// window/spec/resize_edges.rs, window/titlebar/{caption,linux}.rs, runtime/input/titlebar.rs,
// runtime/commit/measure.rs). The Wayland host wiring (decoration mode, window state, and the
// App/WindowSpec/WindowOptions `.resizeEdges(_:)` options) lives with the S3 platform hosts.

import Foundation

/// Controls whether Rune adds interior pointer resize bands inside a window's edges when the
/// Wayland compositor draws server-side decorations (`DecorationMode::Server`) (`rune::ResizeEdges`).
///
/// Interior resize bands are always skipped when the window is full screen, maximized,
/// non-resizable, borderless, or already using Rune's own client-side frame. Unlike Rune's own
/// client-side frame edges, server-decoration resize bands stay outside modal scope so a press
/// near a window edge while a modal is open dismisses the modal instead of resizing.
///
/// Ignored on macOS, Windows, X11, Wayland `DecorationMode::Client`, iOS, Android, and web.
public enum ResizeEdges: String, Sendable, Hashable, Codable {
    /// Framework default: enable interior resize bands (including on tiled sides) on Wayland
    /// `DecorationMode::Server` compositors that draw a frame without exterior grab borders
    /// (currently niri, detected via `NIRI_SOCKET` or `XDG_CURRENT_DESKTOP` containing `niri`),
    /// while leaving compositors with outer grab handles (such as KWin and labwc) untouched so
    /// edge-flush controls and scrollbars keep their hits.
    case auto
    /// Always add interior resize bands on resizable, non-maximized, non-full-screen Wayland
    /// `DecorationMode::Server` windows, regardless of compositor.
    case always
    /// Never add Rune's interior resize bands in `DecorationMode::Server`, for apps that draw
    /// their own `.windowResize()` edges.
    case never

    public static let `default`: ResizeEdges = .auto
}

/// Window sides a frame draws resize bands along (`titlebar::linux::Sides`).
internal struct TitlebarSides: Sendable, Hashable {
    var top: Bool
    var right: Bool
    var bottom: Bool
    var left: Bool

    static let none = TitlebarSides(top: false, right: false, bottom: false, left: false)
    static let all = TitlebarSides(top: true, right: true, bottom: true, left: true)

    var any: Bool { top || right || bottom || left }
}

/// What the server-decoration resize policy needs of its window (`titlebar::linux::WindowState`).
internal struct TitlebarWindowState: Sendable, Hashable {
    var maximized: Bool = false
    var fullScreen: Bool = false
    var resizable: Bool = true
    var tiled: TitlebarSides = .none
}

/// Runtime storage for `Titlebar::{resize_edges_policy, resize_edges_borderless, server_resize_edges}`.
internal struct ServerResizeEdgesState: Sendable, Equatable {
    var policy: ResizeEdges = .auto
    var borderless: Bool = false
    var edges: TitlebarSides? = nil
}

/// Pure resize-band policy and frame builders (`titlebar/linux.rs`, `titlebar/caption.rs`).
internal enum TitlebarResizeEdges {
    /// Window points deep along each side that resize the window (`linux::EDGE`).
    static let edge: Float = 5.0
    /// Points from a corner, along either edge, that resize the window diagonally (`linux::CORNER`).
    static let corner: Float = 16.0
    /// Interior resize bands for Wayland `DecorationMode::Server` (kept outside `ModalScope`)
    /// (`SERVER_EDGES_KEY`).
    static let serverEdgesKey = "rune-resize-edges"

    /// The OS resize cursor for `edge` (`ResizeEdge` → `Cursor::Resize*`).
    static func cursor(for edge: ResizeEdge) -> Cursor {
        switch edge {
        case .north, .south: return .resizeNs
        case .east, .west: return .resizeEw
        case .northWest, .southEast: return .resizeNwse
        case .northEast, .southWest: return .resizeNesw
        }
    }

    /// Whether the Wayland compositor draws server-side decorations without exterior grab borders
    /// (currently niri, detected from a non-empty `NIRI_SOCKET` or a `niri` entry in
    /// colon-separated `XDG_CURRENT_DESKTOP`, matched ASCII case-insensitively)
    /// (`is_no_grab_compositor`).
    static func isNoGrabCompositor(niriSocket: String?, xdgCurrentDesktop: String?) -> Bool {
        if let socket = niriSocket, !socket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        guard let desktop = xdgCurrentDesktop else { return false }
        return desktop.split(separator: ":", omittingEmptySubsequences: false).contains { entry in
            entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "niri"
        }
    }

    private static let detectedNoGrab: Bool = {
        let env = ProcessInfo.processInfo.environment
        return isNoGrabCompositor(niriSocket: env["NIRI_SOCKET"], xdgCurrentDesktop: env["XDG_CURRENT_DESKTOP"])
    }()

    /// Whether this session's Wayland compositor has no exterior grab borders in
    /// `DecorationMode::Server`, cached once from `NIRI_SOCKET` and `XDG_CURRENT_DESKTOP`
    /// (`no_grab_compositor`).
    static func noGrabCompositor() -> Bool { detectedNoGrab }

    /// Interior resize bands for a Wayland `DecorationMode::Server` window (`server_resize_edges`):
    ///
    /// - `nil`: this window does not use Rune's server-decoration resize-band frame (non-Wayland,
    ///   non-server decoration mode, borderless, Rune's own CSD frame, `.never`, or `.auto` on a
    ///   compositor with outer grab handles such as KWin or labwc).
    /// - `.all`: add interior resize bands on all four sides (including tiled sides, since tiling
    ///   compositors such as niri accept `xdg_toplevel.resize` on tiled windows).
    /// - `.none`: keep the frame wrapper so view paths stay stable across full-screen and maximize
    ///   transitions, while suppressing bands when full screen, maximized, or non-resizable.
    static func serverResizeEdges(
        policy: ResizeEdges,
        wayland: Bool,
        decorationMode: DecorationMode,
        noGrabCompositor: Bool,
        borderless: Bool,
        ownFrame: Bool,
        window: TitlebarWindowState
    ) -> TitlebarSides? {
        guard wayland, !borderless, !ownFrame, decorationMode == .server else { return nil }
        let enabled: Bool
        switch policy {
        case .auto: enabled = noGrabCompositor
        case .always: enabled = true
        case .never: enabled = false
        }
        guard enabled else { return nil }
        let active = window.resizable && !window.maximized && !window.fullScreen
        return active ? .all : TitlebarSides.none
    }

    /// Wraps the view's root in the frame key with interior resize bands (`serverEdgesKey`) over
    /// it (`resize_edges_frame`). Keeping the frame when `sides` is empty (for example in full
    /// screen or maximized) keeps the view's element paths stable.
    static func frame<State>(around root: El<State>, sides: TitlebarSides, zoom: Float, fitHeight: Bool) -> El<State> {
        let frame = el().key(TitlebarCaption.frameKey).child(fitHeight ? root.wFull() : root.wFull().hFull())
        guard sides.any else { return frame }
        return frame.child(edges(key: serverEdgesKey, zoom: zoom, sides: sides))
    }

    /// The band inside the window's edges that resizes it: `edge` window points deep along each of
    /// `sides`, and `corner` along both sides of a corner for the diagonals. Each part is a
    /// `.windowResize()` element, so the pointer shows the resize cursor over it and a press there
    /// goes to the compositor, not to what the view drew under it. A side omitted from `sides` has
    /// no band, and the band beside it runs to that end (`caption.rs::edges`).
    static func edges<State>(key: String, zoom: Float, sides: TitlebarSides) -> El<State> {
        let z = zoom > 0 && zoom.isFinite ? zoom : 1
        let e = edge / z, c = corner / z
        let near: Float? = 0
        func band(_ key: String, _ resize: ResizeEdge, _ at: (left: Float?, top: Float?, right: Float?, bottom: Float?),
                  _ w: Float?, _ h: Float?) -> El<State> {
            var part: El<State> = el().key(key).pin(top: at.top, right: at.right, bottom: at.bottom, left: at.left)
                .windowResize(resize).a11yHidden()
            if let w { part = part.w(w) }
            if let h { part = part.h(h) }
            return part
        }
        func arms(_ x: String, _ y: String, _ resize: ResizeEdge,
                  _ at: (left: Float?, top: Float?, right: Float?, bottom: Float?)) -> [El<State>] {
            [band(x, resize, at, c, e), band(y, resize, at, e, c)]
        }
        let nw = sides.top && sides.left, ne = sides.top && sides.right
        let sw = sides.bottom && sides.left, se = sides.bottom && sides.right
        func inset(_ corner: Bool) -> Float? { corner ? c : 0 }
        var parts: [El<State>] = []
        parts.reserveCapacity(12)
        if sides.top { parts.append(band("n", .north, (inset(nw), near, inset(ne), nil), nil, e)) }
        if sides.bottom { parts.append(band("s", .south, (inset(sw), nil, inset(se), near), nil, e)) }
        if sides.left { parts.append(band("w", .west, (near, inset(nw), nil, inset(sw)), e, nil)) }
        if sides.right { parts.append(band("e", .east, (nil, inset(ne), near, inset(se)), e, nil)) }
        if nw { parts.append(contentsOf: arms("nw-x", "nw-y", .northWest, (near, near, nil, nil))) }
        if ne { parts.append(contentsOf: arms("ne-x", "ne-y", .northEast, (nil, near, near, nil))) }
        if sw { parts.append(contentsOf: arms("sw-x", "sw-y", .southWest, (near, nil, nil, near))) }
        if se { parts.append(contentsOf: arms("se-x", "se-y", .southEast, (nil, nil, near, near))) }
        return el().key(key).dir(.ltr).pin(top: 0, right: 0, bottom: 0, left: 0).children(parts)
    }
}

extension Runtime {
    /// The same primary target chooses the resize action and cursor. Looking
    /// through it for a resize ancestor would steal presses from its controls.
    internal func bareResizeEdge(_ node: borrowing FlatNode) -> ResizeEdge? {
        guard let edge = node.el._cold?.windowResizeEdge, !node.el.noWindowDrag,
              hoverAllowed(node), !node.isHidden, !subtreeExiting(node.index) else { return nil }
        let h = node.el.handlers
        guard !h.hasPress, h.onDoubleClick == nil, h.onDrag == nil,
              h.onPointerDown == nil, h.dragOut == nil, node.el.attachedDragOutItem == nil,
              node.el.appDragSource == nil, textboxInput(node.index) == nil else { return nil }
        return edge
    }

    /// Stores the window's configured `ResizeEdges` policy and borderless flag
    /// (`RuntimeCore::set_resize_edges_config`).
    internal func setResizeEdgesConfig(_ policy: ResizeEdges, borderless: Bool) {
        serverResizeEdgesState.policy = policy
        serverResizeEdgesState.borderless = borderless
    }

    /// The window's configured `ResizeEdges` policy and borderless flag (`resize_edges_config`).
    internal func resizeEdgesConfig() -> (ResizeEdges, Bool) {
        (serverResizeEdgesState.policy, serverResizeEdgesState.borderless)
    }

    /// Interior resize bands drawn over the view for Wayland `DecorationMode::Server` windows;
    /// `nil` omits the frame wrapper. A change re-runs the view (`set_server_resize_edges`).
    internal func setServerResizeEdges(_ edges: TitlebarSides?) {
        guard edges != serverResizeEdgesState.edges else { return }
        serverResizeEdgesState.edges = edges
        dirtyCommit(at: currentTime, why: CommitWhy.dirty)
    }
}
