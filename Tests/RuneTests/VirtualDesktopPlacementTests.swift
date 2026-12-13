// crates/rune/src/tooling/virtual_desktop/tests.rs,
// crates/rune/src/window/host/frame_move_tests.rs
import Testing
@testable import Rune

@Suite("Virtual desktop placement and fitted opening", .serialized)
struct VirtualDesktopPlacementTests {
    @Test func pointerPlacementUsesTheSelectedDisplaysLocalPoints() {
        var desktop = VirtualDesktop(displays: [
            VirtualDisplay(id: 1, frame: [0, 0, 1512, 982], scale: 2, primary: true),
            VirtualDisplay(id: 7, frame: [1512, -100, 1920, 1080], scale: 1),
        ], pointer: (2000, 300))
        let offset = OverlayPlacement.atPointer(offset: Vec2(10, -5))
        let request = PlaceRequest(display: .underPointer, placement: offset)
        let size: (Float, Float) = (600, 80)
        let placed = desktop.place(request: request, size: size)
        #expect(placed.displayId == 7)
        #expect(placed.frame == [2010, 295, 600, 80])
        #expect(desktop.placeOverlay(requested: .primary, placement: offset, size: size).frame == [456, 451, 600, 80])
        desktop.pointer = (3430, 979)
        #expect(desktop.place(request: request, size: size).frame == [2832, 900, 600, 80])
    }

    @Test func everyBuilderForwardsResizeAnchorsToTheHost() throws {
        let app = App<Void>(title: "parent", size: Vec2(400, 300), state: ()) { _, _ in el() }
        let launcher = app.resizeAnchor(.bottom).windowOptions(WindowOptions(alwaysOnTop: true))
        #expect(launcher.resizeAnchorValue == .bottom)
        let window = AppWindowSpec(app: launcher, options: WindowOptions(position: (100, 200)))
        #expect(window.resizeAnchorValue == .bottom)
        #expect(window.options.resizeAnchor == .bottom)
        let reset = window.options(WindowOptions(resizeAnchor: .topLeft))
        #expect(reset.resizeAnchorValue == .topLeft)
        #expect(DesktopWindow(key: "reset", spec: reset).resizeAnchor == .topLeft)
        let positioned = app.windowOptions(WindowOptions(resizeAnchor: .bottomRight))
        #expect(positioned.resizeAnchorValue == .bottomRight)
        let configured = AppWindowSpec(app: positioned).resizeAnchor(.left)
            .configuredOptions(WindowOptions().macos { $0.shadow(true) })
        #expect(configured.resizeAnchorValue == .left)
        #expect(configured.desktopBuilder?.resizeAnchorValue == .left)

        var parent = app
        let shared = SharedWindowSpec<Void>("child", title: "child", size: Vec2(100, 120)) { _, _ in el() }
            .resizeAnchor(.bottom).options(WindowOptions(position: (300, 80)))
        #expect(shared.options.resizeAnchor == .bottom)
        parent.sharedWindow(shared)
        let primary = parent.makeRuntime()
        primary.linkPrimarySharedState(owner: parent.handle().shared, waker: Waker())
        defer { withExtendedLifetime(primary) {} }
        let entry = try #require(parent.childWindows.first?.nativeHostEntry as? TypedHostedWindowEntry<Void>)
        let child = DesktopWindow(key: "child", spec: entry.spec, isMain: false)
        defer { child.close() }
        #expect(child.resizeAnchor == .bottom)
        #expect(child.runtime.fitWindowState.anchor == .bottom)
        #expect(shared.options(WindowOptions(resizeAnchor: .topLeft)).resizeAnchor == .topLeft)
    }

    @Test func centeredUsesTheSameOriginAsAnExplicitCenterRequest() {
        let desktop = VirtualDesktop.single(scale: 1)
        let app = App<Void>(title: "window", size: Vec2(600, 400), state: ()) { _, _ in el() }
        let plain = DesktopWindow(app: app, scale: 1)
        plain.start(desktop: desktop)
        #expect(plain.frame == [660, 340, 600, 400])
        let centered = DesktopWindow(app: app.centered(), scale: 1)
        centered.start(desktop: desktop)
        #expect(centered.frame == [660, 170, 600, 400])
        centered.advance(dt: 0)
        centered.runtime.update { _, tx in tx.centerWindow() }
        centered.advance(dt: 1.0 / 60)
        centered.advance(dt: 1.0 / 60)
        #expect(centered.frame == [660, 170, 600, 400])

        let fitted = App<Void>(title: "fitted", size: Vec2(400, 500), state: ()) { _, _ in
            col().wFull().child(el().size(100, 120))
        }.fitContentHeight().centered()
        let window = DesktopWindow(app: fitted, scale: 1)
        window.start(desktop: desktop)
        #expect(window.frame == [760, 240, 400, 120])
        window.advance(dt: 0)
        #expect(!window.frameIsMoving)
    }

    @Test func physicalSizeBelongsToTheTargetDisplayBeforeContentMeasurement() {
        let desktop = VirtualDesktop(displays: [
            VirtualDisplay(id: 1, frame: [0, 0, 1000, 900], scale: 1, primary: true),
            VirtualDisplay(id: 2, frame: [1000, 0, 1200, 960], scale: 2),
        ])
        let app = App<Void>(title: "physical", size: Vec2(400, 500), state: ()) { _, cx in
            col().wFull().child(el().size(100, cx.viewport.x / 2))
        }.windowOptions(WindowOptions(position: (2200, 300), physicalSize: (600, 800)))
        let fixed = DesktopWindow(app: app, scale: 1)
        fixed.start(desktop: desktop)
        #expect(fixed.frame == [1100, 150, 300, 400])
        let fit = DesktopWindow(app: app.fitContentHeight(), scale: 1)
        fit.start(desktop: desktop)
        #expect(fit.frame == [1100, 150, 300, 150])
        #expect(fit.runtime.windowViewport() == Vec2(300, 150))
    }

    @Test func returningPlacementToTheHostClearsExistingVerticalRides() throws {
        let rt = Runtime(state: 0, viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            col().wFull().child(el().key("bottom").size(100, 80))
        }
        rt.fitHeight = true
        rt.setFitResizeAnchor(.bottom)
        _ = rt.frame(at: 0)
        let id = try #require(rt.flatNodes.first { $0.key == "bottom" }?.nodeId)
        #expect(rt.scene.rideVertical(id) == 1)
        rt.fitHeight = false
        rt.update { value, _ in value += 1 }
        _ = rt.frame(at: 1.0 / 60)
        #expect(rt.scene.rideVertical(id) == 0)
        rt.fitHeight = true
        rt.setFitResizeAnchor(.center)
        rt.update { value, _ in value += 1 }
        _ = rt.frame(at: 2.0 / 60)
        #expect(rt.scene.rideVertical(id) == 0.5)
        rt.nativeOverlay = true
        rt.update { value, _ in value += 1 }
        _ = rt.frame(at: 3.0 / 60)
        #expect(rt.scene.rideVertical(id) == 0)
    }

    @Test func firstFitConsumesCenterEvenWhenTheOpeningSizeWasExact() throws {
        func sample(_ initial: Float, centered: Bool = true) -> Runtime<Float> {
            let rt = Runtime(state: initial, viewport: Vec2(400, 500), pixelScale: 1) { height, _ in
                col().wFull().child(el().size(100, height))
            }
            rt.fitHeight = true
            rt.fitWindowState.centering.setCenterOnFirstFit(centered)
            _ = rt.frame(at: 0)
            return rt
        }
        let rt = sample(120)
        let area: [Float] = [0, 0, 1920, 1040]
        let first = try #require(rt.takeWindowFrameRequest())
        #expect(first.center && !first.animate && first.spring == nil)
        let rect = WindowFrame.target(current: [760, 135, 400, 500], outer: first.size,
                                      center: first.center, visible: area)
        #expect(rect == [760, 230, 400, 120])
        rt.setViewport(Vec2(400, 120), pixelScale: 1)
        rt.update { height, tx in height = 260; tx.instant() }
        _ = rt.frame(at: 1.0 / 60)
        let later = try #require(rt.takeWindowFrameRequest())
        #expect(!later.center && !later.animate && later.spring == nil)
        #expect(WindowFrame.target(current: rect, outer: later.size, center: later.center,
                                   visible: area) == [760, 230, 400, 260])

        let exact = sample(500)
        #expect(exact.takeWindowFrameRequest() == nil)
        exact.update { height, _ in height = 320 }
        _ = exact.frame(at: 1.0 / 60)
        #expect(exact.takeWindowFrameRequest()?.center == false)
        #expect(sample(120, centered: false).takeWindowFrameRequest()?.center == false)
    }

    @Test func zoomIsAppliedExactlyOnceWhileSizingAndStepping() {
        let app = App<Float>(title: "zoom", size: Vec2(400, 300), state: 50) { height, cx in
            cx.zoom(2)
            return col().wFull().child(el().size(100, height))
        }.fitContentHeight().centered()
        let window = DesktopWindow(app: app, scale: 1)
        window.start(desktop: .single(scale: 1))
        #expect(window.frame == [760, 245, 400, 100])
        window.advance(dt: 0)
        window.runtime.update { height, tx in height = 100; tx.animated() }
        for _ in 0..<90 {
            window.advance(dt: 1.0 / 60)
            #expect(window.runtime.windowViewport() == Vec2(400, window.frame[3]))
            #expect(window.runtime.viewport.x == 200)
            #expect(window.runtime.pixelScale == 2)
        }
        #expect(window.frame == [760, 245, 400, 200])
    }
}
