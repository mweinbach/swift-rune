import Foundation
import Testing
@testable import Rune

/// Interior resize bands for Wayland `DecorationMode::Server` windows (upstream 28d905ac6:
/// `window/titlebar/linux_tests.rs`, `runtime/input/titlebar_press_tests.rs` server cases).
/// `window/spec/resize_edges_tests.rs` (App/WindowSpec/WindowOptions builders) is host-side (S3).
@Suite
struct Sync3355RuntimeA11yResizeEdgesTests {

    struct St {
        var presses = 0
        var modal = false
    }

    private static func makeRuntime(_ state: St = St()) -> Runtime<St> {
        Runtime<St>(state: state, viewport: Vec2(400, 300), pixelScale: 1.0) { s, _ in
            var root: El<St> = el().key("root").wFull().hFull().onClick { (s: inout St) in s.presses += 1 }
            if s.modal {
                root = root.child(el().key("sheet").size(120, 80).modal(clickOutside: true) { (s: inout St) in s.modal = false })
            }
            return root
        }
    }

    private static func drawn(_ rt: Runtime<St>, _ key: String) -> ElementInfo? {
        rt.elements().first { $0.key == key && !$0.exiting }
    }

    private static let floating = TitlebarWindowState(maximized: false, fullScreen: false, resizable: true, tiled: .none)

    @Test func niriCompositorIsDetectedFromSocketOrXdgCurrentDesktop() {
        typealias R = TitlebarResizeEdges
        // Non-empty NIRI_SOCKET identifies niri regardless of XDG_CURRENT_DESKTOP.
        #expect(R.isNoGrabCompositor(niriSocket: "/run/user/1000/niri.wayland-1.sock", xdgCurrentDesktop: nil))
        #expect(R.isNoGrabCompositor(niriSocket: "/run/user/1000/niri.wayland-1.sock", xdgCurrentDesktop: "KDE"))
        // Blank NIRI_SOCKET falls through to XDG_CURRENT_DESKTOP.
        #expect(!R.isNoGrabCompositor(niriSocket: "", xdgCurrentDesktop: nil))
        #expect(!R.isNoGrabCompositor(niriSocket: "   ", xdgCurrentDesktop: "KDE"))
        #expect(R.isNoGrabCompositor(niriSocket: "   ", xdgCurrentDesktop: "niri"))
        // Colon-separated XDG_CURRENT_DESKTOP entries match ASCII case-insensitively.
        #expect(R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: "niri"))
        #expect(R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: "Niri"))
        #expect(R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: "GNOME:niri"))
        #expect(R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: "niri:wlroots"))
        #expect(R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: " niri : GNOME "))
        // Compositors with outer grab handles or unrelated substrings do not match.
        for desktop in ["KDE", "labwc", "labwc:wlroots", "sway", "Hyprland", "GNOME", "paniri", ""] {
            #expect(!R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: desktop), "desktop=\(desktop)")
        }
        #expect(!R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: nil))
    }

    @Test func serverResizeEdgesRespectsPolicyCompositorAndWindowState() {
        func edges(_ policy: ResizeEdges, wayland: Bool = true, mode: DecorationMode = .server, noGrab: Bool,
                   borderless: Bool = false, ownFrame: Bool = false, _ window: TitlebarWindowState) -> TitlebarSides? {
            TitlebarResizeEdges.serverResizeEdges(policy: policy, wayland: wayland, decorationMode: mode,
                                                  noGrabCompositor: noGrab, borderless: borderless,
                                                  ownFrame: ownFrame, window: window)
        }
        var tiledAll = Self.floating; tiledAll.tiled = .all
        var tiledLeft = Self.floating; tiledLeft.tiled = TitlebarSides(top: true, right: false, bottom: true, left: true)

        // Auto on niri (no outer grab borders): all four sides, including tiled sides.
        for state in [Self.floating, tiledLeft, tiledAll] {
            #expect(edges(.auto, noGrab: true, state) == .all, "Auto on niri must enable all sides for \(state)")
        }
        // Auto on KWin/labwc (outer grab borders): untouched so edge scrollbars are never stolen.
        for state in [Self.floating, tiledLeft, tiledAll] {
            #expect(edges(.auto, noGrab: false, state) == nil, "Auto on KWin/labwc must stay nil for \(state)")
        }
        // Always enables all four sides on any Wayland DecorationMode::Server compositor.
        #expect(edges(.always, noGrab: false, Self.floating) == .all)
        #expect(edges(.always, noGrab: false, tiledAll) == .all)
        // Never opts out even on niri.
        #expect(edges(.never, noGrab: true, Self.floating) == nil)

        // Full screen, maximized, and non-resizable suppress bands (keeping the frame wrapper).
        for policy in [ResizeEdges.auto, .always] {
            var fullScreen = Self.floating; fullScreen.fullScreen = true
            var maximized = Self.floating; maximized.maximized = true
            var fixed = Self.floating; fixed.resizable = false
            for suppressed in [fullScreen, maximized, fixed] {
                #expect(edges(policy, noGrab: true, suppressed) == TitlebarSides.none, "\(policy) \(suppressed)")
            }
        }

        // Non-Wayland, client decorations, borderless, and Rune's own frame never use the bands.
        for policy in [ResizeEdges.auto, .always, .never] {
            #expect(edges(policy, wayland: false, noGrab: true, Self.floating) == nil)
            #expect(edges(policy, mode: .client, noGrab: true, Self.floating) == nil)
            #expect(edges(policy, mode: .unknown, noGrab: true, Self.floating) == nil)
            #expect(edges(policy, noGrab: true, borderless: true, Self.floating) == nil)
            #expect(edges(policy, noGrab: true, ownFrame: true, Self.floating) == nil)
        }
        #expect(ResizeEdges.default == .auto)
    }

    @Test func serverResizeEdgesResizeAllSidesAndCornersWithoutBlockingInterior() {
        let rt = Self.makeRuntime()
        rt.setServerResizeEdges(.all)
        _ = rt.frame(at: 0.0)

        #expect(Self.drawn(rt, TitlebarCaption.frameKey) != nil)
        #expect(Self.drawn(rt, TitlebarResizeEdges.serverEdgesKey) != nil)
        #expect(Self.drawn(rt, TitlebarCaption.buttonsKey) == nil, "DecorationMode::Server draws no caption buttons")

        let cases: [((Float, Float), ResizeEdge, Cursor)] = [
            ((200, 2), .north, .resizeNs),
            ((200, 297), .south, .resizeNs),
            ((2, 150), .west, .resizeEw),
            ((397, 150), .east, .resizeEw),
            ((2, 2), .northWest, .resizeNwse),
            ((10, 2), .northWest, .resizeNwse),
            ((390, 3), .northEast, .resizeNesw),
            ((3, 290), .southWest, .resizeNesw),
            ((397, 297), .southEast, .resizeNwse),
        ]
        var t = 0.01
        for ((x, y), edge, cursor) in cases {
            rt.pointerMove(to: Vec2(x, y), at: t)
            #expect(rt.currentCursor() == cursor, "at \(x), \(y)")
            rt.pointerDown(at: Vec2(x, y), at: t)
            #expect(rt.takeResizeAction() == edge, "at \(x), \(y)")
            rt.pointerUp(at: Vec2(x, y), at: t)
            t += 0.01
        }
        _ = rt.frame(at: 0.1)
        #expect(rt.state.presses == 0, "edge presses must not leak to the view")

        // Interior points pass through to the view.
        rt.pointerDown(at: Vec2(200, 150), at: 0.15)
        #expect(rt.takeResizeAction() == nil)
        rt.pointerUp(at: Vec2(200, 150), at: 0.15)
        _ = rt.frame(at: 0.2)
        #expect(rt.state.presses == 1)

        // Suppressing edges (full screen / maximized / non-resizable) drops the bands while keeping
        // the frame so view node paths remain stable.
        let rootPathBefore = Self.drawn(rt, "root")?.path
        rt.setServerResizeEdges(TitlebarSides.none)
        _ = rt.frame(at: 0.3)
        #expect(Self.drawn(rt, TitlebarCaption.frameKey) != nil)
        #expect(Self.drawn(rt, TitlebarResizeEdges.serverEdgesKey) == nil)
        #expect(Self.drawn(rt, "root")?.path == rootPathBefore)
        rt.pointerDown(at: Vec2(200, 2), at: 0.35)
        #expect(rt.takeResizeAction() == nil)
        rt.pointerUp(at: Vec2(200, 2), at: 0.35)
        _ = rt.frame(at: 0.4)
        #expect(rt.state.presses == 2, "suppressed edge lets press reach the view")

        // `nil` removes the frame wrapper entirely.
        rt.setServerResizeEdges(nil)
        _ = rt.frame(at: 0.5)
        #expect(Self.drawn(rt, TitlebarCaption.frameKey) == nil)
    }

    @Test func serverResizeEdgesStayOutsideModalScopeSoPressesDismissOpenModals() {
        let rt = Self.makeRuntime(St(presses: 0, modal: true))
        rt.setServerResizeEdges(.all)
        _ = rt.frame(at: 0.0)

        // Hovering a server resize edge while a modal is open does not show a resize cursor.
        rt.pointerMove(to: Vec2(200, 2), at: 0.01)
        #expect(rt.currentCursor() == .default)

        // Pressing a server resize edge outside the modal dismisses the modal instead of resizing.
        rt.pointerDown(at: Vec2(200, 2), at: 0.02)
        #expect(rt.takeResizeAction() == nil, "press over open modal must not start resize")
        rt.pointerUp(at: Vec2(200, 2), at: 0.02)
        _ = rt.frame(at: 0.1)
        #expect(!rt.state.modal, "press on server resize band must dismiss the open modal")

        // Once the modal is closed, the same band resumes resizing.
        rt.pointerMove(to: Vec2(200, 2), at: 0.11)
        #expect(rt.currentCursor() == .resizeNs)
        rt.pointerDown(at: Vec2(200, 2), at: 0.12)
        #expect(rt.takeResizeAction() == .north)
        rt.pointerUp(at: Vec2(200, 2), at: 0.12)
    }

    @Test func resizeEdgesConfigRoundTrips() {
        let rt = Self.makeRuntime()
        #expect(rt.resizeEdgesConfig().0 == .auto)
        #expect(rt.resizeEdgesConfig().1 == false)
        rt.setResizeEdgesConfig(.never, borderless: true)
        #expect(rt.resizeEdgesConfig().0 == .never)
        #expect(rt.resizeEdgesConfig().1 == true)
    }
}
