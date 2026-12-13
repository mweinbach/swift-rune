import Testing
@testable import Rune

@MainActor
@Suite("Client and server titlebar geometry")
struct LinuxFrameChromeTests {
    @Test func choosingFrameOwnershipOnlyProbesWaylandWhenNecessary() {
        var probes = 0
        func choose(_ bar: Titlebar?, _ force: Bool?, _ wayland: Bool) -> Bool {
            LinuxTitlebar.decideOwnFrame(titlebar: bar, forced: force, wayland: wayland) {
                probes += 1
                return true
            }
        }
        let bar = Titlebar(height: 36)
        #expect(!choose(nil, true, true))
        #expect(!choose(bar.ownFrame(true), false, true))
        #expect(choose(bar, true, false))
        #expect(choose(bar.ownFrame(true), nil, true))
        #expect(!choose(bar, nil, false))
        #expect(probes == 0)
        #expect(choose(bar, nil, true))
        #expect(probes == 1)
    }

    @Test func tiledEdgesAndDesktopActionsFilterClientControls() {
        let wm = WindowManagerState(decorationMode: .client, tiledEdges: TiledEdges(top: true, left: true),
                                    actions: WindowActions(maximize: false))
        let layout = LinuxTitlebar.ButtonLayout.parse("close,minimize,maximize:")
        let bar = Titlebar(height: 36)
        func caption(_ bar: Titlebar, rtl: Bool = false, maximized: Bool = false,
                     fullscreen: Bool = false) -> TitlebarCaption {
            LinuxTitlebar.caption(bar, layout: layout, maximized: maximized, fullScreen: fullscreen,
                                  resizable: true, wm: wm, rtl: rtl)
        }
        let client = caption(bar)
        #expect(client.buttons == [.minimize, .close])
        #expect(client.mirrored)
        #expect(!caption(bar, rtl: true).mirrored)
        #expect(client.width(scale: 1) == 78)
        #expect(client.edges == .init(right: true, bottom: true))
        #expect(caption(bar.controls(false)).edges == client.edges)
        #expect(caption(bar.controls(false)).width(scale: 1) == 0)
        #expect(caption(bar, maximized: true).edges == .none)
        #expect(caption(bar, fullscreen: true).buttons.isEmpty)
        #expect(caption(bar, fullscreen: true).edges == .none)
    }

    @Test func roundControlsStayOutsideAppClipsAndPreserveIdentityAcrossFullscreen() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(320, 100)) { _, _ in el().key("app").p(18).clip() }
        let base = Titlebar(height: 36).ownFrame(true)
        func sync(_ bar: Titlebar, _ full: Bool = false, _ rtl: Bool = false) {
            rt.syncLinuxChrome(titlebar: bar, ownFrame: true, wayland: true, resizable: true,
                maximized: false, fullScreen: full, wm: .default, layout: .default, noGrab: false, rtl: rtl)
        }
        sync(base)
        _ = rt.frame(at: 0)
        let app = try #require(rt.element(byKey: "app")).path
        #expect(rt.windowChromeInsets() == ChromeInsets(trailing: 115, height: 36))
        #expect(rt.element(byKey: "rune-caption-close")?.rect == [284, 6, 24, 24])
        #expect(rt.element(byKey: ResizeBands.edgesKey) != nil)
        #expect(rt.accessibilityAction("rune-caption-close", .press))
        #expect(rt.takeUserCloseRequest())
        #expect(!rt.closeWindowRequested)
        sync(base, false, true)
        _ = rt.frame(at: 1)
        #expect(rt.windowChromeInsets() == ChromeInsets(leading: 115, height: 36))
        #expect(rt.element(byKey: "rune-caption-close")?.target == [12, 6, 24, 24])
        sync(base.controls(false))
        _ = rt.frame(at: 2)
        #expect(rt.windowChromeInsets() == ChromeInsets(height: 36))
        #expect(rt.element(byKey: "rune-caption-close") == nil)
        #expect(rt.element(byKey: ResizeBands.edgesKey) != nil)
        sync(base, true)
        _ = rt.frame(at: 3)
        #expect(rt.element(byKey: "app")?.path == app)
        #expect(rt.element(byKey: ResizeBands.edgesKey) == nil)
        #expect(rt.element(byKey: TitlebarCaption.buttonsKey) == nil)
        sync(base)
        _ = rt.frame(at: 4)
        #expect(rt.element(byKey: "app")?.path == app)
        #expect(rt.element(byKey: "rune-caption-close") != nil)
    }

    @Test func serverDecoratedWaylandKeepsWrapperWhileResizeBandsDisappear() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(320, 100)) { _, _ in el().key("app") }
        func sync(maximized: Bool, noGrab: Bool) {
            rt.syncLinuxChrome(titlebar: nil, ownFrame: false, wayland: true, resizable: true,
                maximized: maximized, fullScreen: false, wm: WindowManagerState(decorationMode: .server),
                layout: .default, noGrab: noGrab, rtl: false)
        }
        rt.setResizeEdgesConfig(.auto, borderless: false)
        sync(maximized: false, noGrab: true)
        _ = rt.frame(at: 0)
        let app = try #require(rt.element(byKey: "app")).path
        #expect(rt.element(byKey: TitlebarResizeEdges.serverEdgesKey) != nil)
        sync(maximized: true, noGrab: true)
        _ = rt.frame(at: 1)
        #expect(rt.element(byKey: TitlebarResizeEdges.serverEdgesKey) == nil)
        #expect(rt.element(byKey: "app")?.path == app)
        #expect(rt.element(byKey: TitlebarCaption.frameKey) != nil)
        sync(maximized: false, noGrab: false)
        _ = rt.frame(at: 2)
        #expect(rt.element(byKey: TitlebarCaption.frameKey) == nil)
    }

    @Test func malformedPropertiesAndExtremeCoordinatesCannotWrapTilingCalculations() {
        typealias WM = X11WmState
        let monitor = WM.PixelRect(x: 0, y: 20, width: 1920, height: 1060)
        #expect(WM.resolveWorkArea(netWorkarea: nil, currentDesktop: nil, monitor: monitor) == monitor)
        #expect(WM.resolveWorkArea(netWorkarea: [0, 0, 1500], currentDesktop: .max, monitor: monitor) == monitor)
        #expect(WM.resolveWorkArea(netWorkarea: [0, 0, 1600, 1100], currentDesktop: .max,
                                   monitor: monitor) == .init(x: 0, y: 20, width: 1600, height: 1060))
        var raw = WM.RawSnapshot(wmState: [2], actionAtoms: .init(stateMaximizedHorz: 1, stateMaximizedVert: 2),
            outerRect: .init(x: .min, y: 0, width: 400, height: 1024),
            workArea: .init(x: .max - 2000, y: 0, width: 2000, height: 1024))
        #expect(WM.decodeTiledEdges(raw, edgesAdvertised: false) == nil)
        raw.outerRect = .init(x: .max - 400, y: 0, width: 400, height: 1024)
        #expect(WM.decodeTiledEdges(raw, edgesAdvertised: false) == TiledEdges(top: true, right: true, bottom: true))
    }
}
