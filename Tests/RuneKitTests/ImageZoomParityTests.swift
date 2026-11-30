import Foundation
import Testing
@testable import RuneKit
@testable import Rune

@Suite("RuneKit ImageZoom, Preview & Stage Parity Tests (Increment 2)")
struct ImageZoomParityTests {
    private struct PreviewApp {
        var zoom = ImageZoom()
        var open = true
    }

    private func makePreviewRuntime(withExitTransition: Bool = false) -> Runtime<PreviewApp> {
        let rt = Runtime<PreviewApp>(state: PreviewApp(), viewport: Vec2(1000, 700)) { app, _ in
            let root: El<PreviewApp> = el().wFull().hFull()
            guard app.open else { return root }
            let picture: El<PreviewApp> = el().key("picture")
            let preview = Preview(\PreviewApp.zoom, natural: Vec2(800, 600), image: picture)
                .onClose { s, _ in s.open = false }
                .build(app.zoom, kit: Kit.neutral(dark: true), window: Vec2(1000, 700))
            let animated = withExitTransition
                ? preview.animate(Tok.Motion.SNAPPY).transition(Transition(insertion: .identity, removal: TransitionEffect(zeroOpacity: 0)))
                : preview
            return root.child(animated)
        }
        rt.frame(at: 0)
        return rt
    }

    @Test("Very small fitted images can zoom to their full natural detail")
    func tinyFitRatiosAndZoomLimits() {
        let ratio: Float = 0.00001
        #expect(ImageZoomMath.maxScale(fitRatio: ratio) == 800_000)
        #expect(ImageZoomMath.detailScale(fitRatio: ratio) == 100_000)
        #expect(ImageZoomMath.maxScale(fitRatio: 0) == .infinity)
        #expect(ImageZoomMath.detailScale(fitRatio: 0) == .infinity)
        for invalid: Float in [-0.0, -1, .nan, .infinity, -.infinity] {
            #expect(ImageZoomMath.maxScale(fitRatio: invalid) == 1)
            #expect(ImageZoomMath.detailScale(fitRatio: invalid) == 2)
        }
        let tiny = Float.leastNormalMagnitude / 2
        #expect(StageZoom(fit: tiny).maxZoom() == 1 / tiny)
        #expect(StageZoom(fit: 0).maxZoom() == .infinity)
        let zoom = ImageZoom()
        _ = zoom.measure(window: Vec2(140, 120), natural: Vec2(10_000_000, 10_000))
        #expect(zoom.fitRatio == ratio && zoom.bounds.maxScale == 800_000)
        #expect(ImageZoom(view: ZoomView(scale: 100_000_000), fitRatio: 0).level == 1192)
        #expect(ImageZoom(view: ZoomView(scale: .infinity)).level == UInt32.max)
        #expect(ImageZoom(view: ZoomView(scale: .nan)).level == 0)
    }

    @Test("escape_on_a_zoomed_image_fits_it_before_closing (tests/image_zoom.rs)")
    func escapeOnZoomedImageFitsBeforeClosing() {
        let rt = makePreviewRuntime()
        var tx = Tx()
        _ = rt.state.zoom.measure(window: Vec2(1000, 700), natural: Vec2(800, 600))
        rt.state.zoom.zoomIn(tx: &tx, now: 0)
        rt.markNeedsCommit()
        rt.frame(at: 0)
        // Focus preview via click on image center (not backdrop!)
        rt.pointerDown(at: Vec2(500, 350), at: 0)
        rt.pointerUp(at: Vec2(500, 350), at: 0)
        rt.frame(at: 0)
        #expect(rt.state.open)
        #expect(rt.state.zoom.ownsEscape)

        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.016)
        rt.frame(at: 0.016)
        #expect(rt.state.open && !rt.state.zoom.ownsEscape, "the first Escape fits")

        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.032)
        rt.frame(at: 0.032)
        #expect(!rt.state.open, "the second Escape closes")
    }

    @Test("closing_mid_glide_still_animates_the_close (tests/image_zoom.rs)")
    func closingMidGlideStillAnimatesClose() {
        let rt = makePreviewRuntime(withExitTransition: true)
        var tx = Tx()
        _ = rt.state.zoom.measure(window: Vec2(1000, 700), natural: Vec2(800, 600))
        var t = 0.0
        rt.state.zoom.zoomIn(tx: &tx, now: t)
        for _ in 0..<2 {
            t += 1.0 / 60.0
            _ = rt.state.zoom.poll(now: t, tx: &tx)
        }
        rt.markNeedsCommit()
        rt.frame(at: t)
        rt.pointerDown(at: Vec2(500, 350), at: t)
        rt.pointerUp(at: Vec2(500, 350), at: t)
        rt.frame(at: t)
        #expect(rt.state.open)
        #expect(rt.state.zoom.isZoomed)

        t += 1.0 / 60.0
        _ = rt.keyDown(KeyEvent(key: .escape), at: t)
        rt.frame(at: t)
        #expect(rt.state.open, "first Escape fits without closing")
        for _ in 0..<3 {
            t += 1.0 / 60.0
            var pollTx = Tx()
            _ = rt.state.zoom.poll(now: t, tx: &pollTx)
            rt.markNeedsCommit()
            rt.frame(at: t)
        }
        #expect(rt.state.zoom.isGliding)
        t += 1.0 / 60.0
        _ = rt.keyDown(KeyEvent(key: .escape), at: t)
        rt.frame(at: t)
        #expect(!rt.state.open, "the second Escape closes mid-glide")
        let leaving = rt.element(byKey: ImageZoomKeys.preview)
        #expect(leaving?.exiting == true)
    }

    @Test("ImageZoom gesture machine: backdrop click, moved pan suppression, glide lifecycle & follow")
    func imageZoomGestureMachine() {
        var state = ImageZoomMachineState.default

        // Backdrop press & release without moving closes
        #expect(imageZoomStep(&state, .pointerDown(onBody: true, onBackdrop: true, zoomed: false, at: Vec2(10, 10))) == [])
        #expect(imageZoomStep(&state, .pointerUp) == [])
        #expect(imageZoomStep(&state, .click(onBackdrop: true)) == [.close])
        #expect(state == .still(.idle))

        // Zoomed pan that moved suppresses backdrop close even on backdrop release
        #expect(imageZoomStep(&state, .pointerDown(onBody: true, onBackdrop: true, zoomed: true, at: Vec2(10, 10))) == [])
        #expect(state.isDragging)
        #expect(imageZoomStep(&state, .pointerMoved(at: Vec2(25, 18))) == [.pan(Vec2(15, 8))])
        #expect(imageZoomStep(&state, .pointerUp) == [])
        #expect(imageZoomStep(&state, .click(onBackdrop: true)) == [])
        #expect(!state.isDragging)

        // GlideStart emits .frames once; repeated GlideStart does not re-emit .frames
        #expect(imageZoomStep(&state, .glideStart(now: 1.0)) == [.frames])
        #expect(imageZoomStep(&state, .glideStart(now: 1.05)) == [])
        #expect(imageZoomStep(&state, .glideSettled(zoomed: true)) == [])
        #expect(state == .still(.idle))

        // Follow snaps out of gliding immediately
        _ = imageZoomStep(&state, .glideStart(now: 2.0))
        _ = imageZoomStep(&state, .follow(zoomed: false))
        #expect(state == .still(.idle))
    }

    @Test("ImageZoom level, detail double-click, keys, reducedMotion & poll convergence")
    func imageZoomControlsAndReducedMotion() {
        var zoom = ImageZoom()
        let (body, fitted) = zoom.measure(window: Vec2(1000, 700), natural: Vec2(1600, 1200))
        #expect(body[2] > 0 && fitted.x > 0 && fitted.y > 0)
        let r = zoom.imageRect(body: body, fitted: fitted)
        #expect(r[2] == fitted.x && r[3] == fitted.y)
        #expect(zoom.level == UInt32((zoom.fitRatio * 100).rounded()))

        var tx = Tx()
        // Double-click detail zooms toward 100% (or 2x)
        zoom.detail(at: .zero, tx: &tx, now: 0)
        #expect(zoom.isGliding)
        #expect(zoom.ownsEscape)
        var t = 0.0
        for _ in 0..<60 {
            t += 1.0 / 60.0
            if !zoom.poll(now: t, tx: &tx) { break }
        }
        #expect(!zoom.isGliding)
        #expect(zoom.level == 100)

        // Keyboard shortcuts: Cmd+=, Cmd+-, 0
        let otherModifier = KeyPlatform.current == .mac ? Mods(ctrl: true) : Mods(logo: true)
        #expect(zoom.handleKey(KeyEvent(key: .command("+"), mods: otherModifier), tx: &tx, now: t) == nil)
        #expect(zoom.handleKey(KeyEvent(key: .command("+"), mods: RuneKitTestKey.primaryMods()), tx: &tx, now: t) == false)
        #expect(zoom.glide.goal.scale > 1.0)
        #expect(zoom.handleKey(KeyEvent(key: .text("0")), tx: &tx, now: t) == false)
        #expect(!zoom.ownsEscape)

        // Reduced motion snaps without entering gliding
        var rm = ImageZoom(reducedMotion: true)
        _ = rm.measure(window: Vec2(1000, 700), natural: Vec2(1600, 1200))
        rm.zoomIn(tx: &tx, now: 0)
        #expect(!rm.isGliding)
        #expect(rm.isZoomed)
    }

    @Test("StageZoom, stageStep drag threshold, and Stage view build")
    func stageZoomAndControls() {
        var g = StageGesture.idle
        #expect(stageStep(&g, .click) == [.toggle])

        // Below 3px threshold stays unmoved -> click still toggles
        _ = stageStep(&g, .pointerDown(zoomed: true, at: Vec2(100, 100)))
        #expect(stageStep(&g, .pointerMoved(at: Vec2(101, 101))) == [])
        _ = stageStep(&g, .pointerUp)
        #expect(g == .idle)

        // Above 3px threshold pans -> PointerUp sets suppressClick -> Click is absorbed
        _ = stageStep(&g, .pointerDown(zoomed: true, at: Vec2(100, 100)))
        #expect(stageStep(&g, .pointerMoved(at: Vec2(105, 100))) == [.pan(Vec2(5, 0))])
        _ = stageStep(&g, .pointerUp)
        #expect(g == .suppressClick)
        #expect(stageStep(&g, .click) == [])
        #expect(g == .idle)

        // StageZoom grows flag & zoom bounds
        var sz = StageZoom()
        sz.measure(size: Vec2(800, 600), natural: Vec2(200, 100), grows: false)
        #expect(sz.fit == 1.0)
        sz.measure(size: Vec2(800, 600), natural: Vec2(200, 100), grows: true)
        #expect(sz.fit > 1.0)

        var tx = Tx()
        sz.zoomBy(1.25, tx: &tx)
        #expect(sz.isZoomed)
        sz.reset(tx: &tx)
        #expect(!sz.isZoomed)

        struct StageApp { var stage = StageZoom() }
        let rt = Runtime<StageApp>(state: StageApp(), viewport: Vec2(800, 600)) { app, _ in
            Stage(\StageApp.stage, natural: Vec2(400, 300), image: el().key("pic"))
                .build(app.stage, kit: Kit.neutral(dark: true), size: Vec2(800, 600))
        }
        rt.frame(at: 0)
        #expect(rt.element(byKey: "artifact-stage") != nil)
        #expect(rt.element(byKey: "preview-controls") != nil)
        #expect(rt.element(byKey: "stage-zoom-in") != nil)
        #expect(rt.element(byKey: "stage-zoom-out") != nil)
        #expect(rt.element(byKey: "stage-fit") != nil)

        // Preview controlsTransition + backdrop click when zoomed
        let previewRt = makePreviewRuntime()
        _ = previewRt.state.zoom.measure(window: Vec2(1000, 700), natural: Vec2(800, 600))
        var zoomTx = Tx()
        previewRt.state.zoom.follow(ZoomView(scale: 1.5, x: 0, y: 0), tx: &zoomTx)
        let built = Preview(\PreviewApp.zoom, natural: Vec2(800, 600), image: el().key("p"))
            .controlsTransition(.opacity)
            .build(previewRt.state.zoom, kit: Kit.neutral(dark: true), window: Vec2(1000, 700))
        #expect(built.children.count >= 2)
        // Backdrop click outside image closes even when zoomed
        previewRt.pointerDown(at: Vec2(10, 10), at: 0.1)
        previewRt.pointerUp(at: Vec2(10, 10), at: 0.1)
        previewRt.frame(at: 0.1)
        #expect(!previewRt.state.open)
    }

    // MARK: - Wave 3B Parity Tests (`image_zoom/{mod,stage,stage_tests}.rs`, `tests/integration/image_zoom.rs`)

    @Test("Preview.onKey runs before zoom keys and declined keys still zoom (#1338)")
    func previewOnKeyRunsBeforeZoomKeys() {
        struct KeyApp {
            var zoom = ImageZoom()
            var open = true
            var stepped = 0
        }
        let rt = Runtime<KeyApp>(state: KeyApp(), viewport: Vec2(1000, 700)) { app, _ in
            let root: El<KeyApp> = el().wFull().hFull()
            guard app.open else { return root }
            let preview = Preview(\KeyApp.zoom, natural: Vec2(800, 600), image: el().key("picture"))
                .onClose { s, _ in s.open = false }
                .onKey { s, ev, _ in
                    if ev.key == .arrowRight {
                        s.stepped += 1
                        return true
                    }
                    return false
                }
                .build(app.zoom, kit: Kit.neutral(dark: true), window: Vec2(1000, 700))
            return root.child(preview)
        }
        rt.frame(at: 0)
        rt.update(at: 0.01) { s, tx in
            tx.focus(ImageZoomKeys.preview, focusVisible: false)
            s.zoom.zoomIn(tx: &tx)
        }
        rt.frame(at: 0.02)
        #expect(rt.state.zoom.ownsEscape)

        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 0.03)
        rt.frame(at: 0.04)
        #expect(rt.state.stepped == 1, "the hook took the arrow")

        rt.update(at: 0.05) { s, tx in s.zoom.fit(tx: &tx) }
        rt.frame(at: 0.06)
        _ = rt.keyDown(KeyEvent(key: .command("="), mods: RuneKitTestKey.primaryMods()), at: 0.07)
        rt.frame(at: 0.08)
        #expect(rt.state.zoom.ownsEscape, "Cmd+= still zooms in through the preview")

        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.09)
        rt.frame(at: 0.10)
        #expect(rt.state.open && !rt.state.zoom.ownsEscape, "Escape still fits first")

        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.11)
        rt.frame(at: 0.12)
        #expect(!rt.state.open, "second Escape closes")
        #expect(rt.state.stepped == 1)
    }

    @Test("Preview.panCursors(false) leaves a zoomed image on the arrow cursor (#2122)")
    func previewPanCursorsToggle() {
        struct PlainApp {
            var zoom = ImageZoom()
            var hands: Bool
        }
        for (hands, expected) in [(true, Cursor.grab), (false, Cursor.default)] {
            let rt = Runtime<PlainApp>(state: PlainApp(hands: hands), viewport: Vec2(1000, 700)) { app, _ in
                let preview = Preview(\PlainApp.zoom, natural: Vec2(800, 600), image: el().key("picture"))
                    .panCursors(app.hands)
                return el().wFull().hFull().child(
                    preview.build(app.zoom, kit: Kit.neutral(dark: true), window: Vec2(1000, 700), reducedMotion: true)
                )
            }
            rt.frame(at: 0)
            rt.pointerMove(to: Vec2(500, 300), at: 0.01)
            #expect(rt.currentCursor() == .default)
            rt.update(at: 0.02) { s, tx in
                tx.focus(ImageZoomKeys.preview, focusVisible: false)
                s.zoom.zoomIn(tx: &tx)
            }
            rt.frame(at: 0.03)
            rt.pointerMove(to: Vec2(501, 300), at: 0.04)
            #expect(rt.currentCursor() == expected)
        }
    }

    @Test("StageZoom bounds extreme wheel zooms, keeps ordinary factors, and fixes default glyphs (stage_tests.rs, r472)")
    func stageZoomWheelBoundsAndDefaultGlyphs() {
        func makeStage() -> StageZoom {
            let z = StageZoom()
            _ = z.measureSync(fit: 0.5, size: Vec2(400, 300), natural: Vec2(1600, 1200))
            return z
        }
        func pinch(_ z: inout StageZoom, dy: Float) {
            var tx = Tx()
            let cmd = Mods(cmd: true)
            #expect(z.handleWheel(WheelEvent(dx: 0, dy: dy, mods: cmd, x: 200, y: 150), tx: &tx))
        }

        var z = makeStage()
        pinch(&z, dy: 1.0e6)
        #expect(abs(z.zoom - expf(0.3)) < 1e-5, "one wheel event zooms at most e^0.3")
        for dy: Float in [.infinity, -1.0e9, -.infinity, .nan] {
            pinch(&z, dy: dy)
            #expect(z.zoom.isFinite && z.zoom >= z.minZoom() && z.zoom <= z.maxZoom())
            #expect(z.pan.x.isFinite && z.pan.y.isFinite)
        }

        var z2 = makeStage()
        pinch(&z2, dy: 10.0)
        #expect(abs(z2.zoom - expf(0.1)) < 1e-5)
        pinch(&z2, dy: -10.0)
        #expect(abs(z2.zoom - 1.0) < 1e-5)

        let k = Kit.neutral(dark: true)
        let stageIcons = Stage<Int>.defaultIcons(k)
        #expect(stageIcons.zoomIn == KitIcons.plus)
        #expect(stageIcons.zoomOut == k.glyph.dash)
        #expect(stageIcons.fit == KitIcons.fit)
        let previewIcons = Preview<Int>.defaultIcons(k)
        #expect(previewIcons.minus == k.glyph.dash)
        #expect(previewIcons.plus == KitIcons.plus)

        // measureSync returns pan-zero base and clamps livePan on resize
        var z3 = makeStage()
        var tx = Tx()
        z3.zoomBy(2.0, tx: &tx)
        #expect(z3.handleWheel(WheelEvent(dx: 150, dy: -90, x: 200, y: 150), tx: &tx))
        #expect(z3.pan == Vec2(150, -90))
        #expect(z3.livePan.get() == Vec2(150, -90))

        let base = z3.measureSync(fit: 0.5, size: Vec2(400, 300), natural: Vec2(1600, 1200))
        #expect(base == [-600, -450, 1600, 1200])
        #expect(z3.rect() == [-450, -540, 1600, 1200])
        #expect(z3.livePan.get() == Vec2(150, -90))

        let smaller = z3.measureSync(fit: 0.1, size: Vec2(400, 300), natural: Vec2(1600, 1200))
        #expect(smaller == [40, 30, 320, 240])
        #expect(z3.livePan.get() == Vec2(80, -60))

        z3.reset(tx: &tx)
        #expect(z3.pan == .zero && z3.livePan.get() == .zero)
    }

    @Test("Stage & Preview live-pan moves image without rebuilding view and keeps exact coordinates (r490)")
    func stageAndPreviewLivePanParity() {
        func approx4(_ a: [Float], _ b: [Float]) -> Bool {
            a.count == 4 && b.count == 4 && (0..<4).allSatisfy { abs(a[$0] - b[$0]) < 1e-2 }
        }
        func rectOf<S>(_ rt: Runtime<S>, _ key: String) -> [Float] {
            rt.elements().first { !$0.exiting && $0.key == key }!.rect
        }

        // 1. Stage live-pan + zero view builds
        final class Counter: @unchecked Sendable { var value = 0 }
        struct StageApp {
            var zoom = StageZoom()
            var size = Vec2(400, 300)
            let builds = Counter()
        }
        let stageRt = Runtime<StageApp>(state: StageApp(), viewport: Vec2(400, 300)) { s, _ in
            s.builds.value += 1
            let image: El<StageApp> = el().key("stage-picture").bg(.white)
            return el().wFull().hFull().child(
                Stage(update: { st, body in body(&st.zoom) }, natural: Vec2(1600, 1200), image: image)
                    .build(s.zoom, kit: Kit.neutral(dark: true), size: s.size)
            )
        }
        stageRt.frame(at: 0)
        stageRt.checkLiveOnly(false)
        stageRt.update(at: 0.1) { s, tx in s.zoom.zoomBy(2.0, tx: &tx) }
        stageRt.frame(at: 0.1)
        let stageStart = rectOf(stageRt, "stage-picture")
        #expect(approx4(stageStart, [-136, -102, 672, 504]))

        let buildsBeforeDown = stageRt.state.builds.value
        stageRt.pointerDown(at: Vec2(200, 150), at: 1.0)
        stageRt.frame(at: 1.0)
        #expect(stageRt.state.builds.value == buildsBeforeDown + 1)
        #expect(stageRt.currentCursor() == .grabbing)

        let buildsAfterDown = stageRt.state.builds.value
        let skipsBeforeDrag = stageRt.liveOnlyEvents
        stageRt.pointerMove(to: Vec2(210, 155), at: 1.01)
        stageRt.frame(at: 1.01)
        stageRt.pointerMove(to: Vec2(230, 165), at: 1.02)
        stageRt.frame(at: 1.02)
        stageRt.pointerMove(to: Vec2(240, 170), at: 1.025)
        stageRt.pointerMove(to: Vec2(250, 175), at: 1.03)
        stageRt.frame(at: 1.03)
        #expect(stageRt.state.builds.value == buildsAfterDown, "active drag pans must not rebuild the view")
        #expect(stageRt.liveOnlyEvents == skipsBeforeDrag + 4)
        let afterDrag = rectOf(stageRt, "stage-picture")
        #expect(approx4(afterDrag, [stageStart[0] + 50, stageStart[1] + 25, stageStart[2], stageStart[3]]))

        stageRt.pointerUp(at: Vec2(250, 175), at: 1.04)
        stageRt.frame(at: 1.04)
        #expect(stageRt.state.builds.value == buildsAfterDown + 1)
        #expect(stageRt.currentCursor() == .grab)

        let buildsBeforeWheel = stageRt.state.builds.value
        let skipsBeforeWheel = stageRt.liveOnlyEvents
        stageRt.wheelEvent(WheelEvent(dx: -20, dy: -10, x: 200, y: 150), now: 1.05)
        stageRt.frame(at: 1.05)
        #expect(stageRt.state.builds.value == buildsBeforeWheel)
        #expect(stageRt.liveOnlyEvents == skipsBeforeWheel + 1)
        let afterWheel = rectOf(stageRt, "stage-picture")
        #expect(approx4(afterWheel, [stageStart[0] + 30, stageStart[1] + 15, stageStart[2], stageStart[3]]))

        // 2. Preview live-pan + zero view builds
        struct PreviewPanApp {
            var zoom = ImageZoom()
            let builds = Counter()
        }
        let previewRt = Runtime<PreviewPanApp>(state: PreviewPanApp(), viewport: Vec2(1000, 700)) { s, _ in
            s.builds.value += 1
            let preview = Preview<PreviewPanApp>(
                update: { st, body in body(&st.zoom) },
                natural: Vec2(1600, 1200),
                image: el().key("picture").bg(.white)
            )
            return el().wFull().hFull().child(
                preview.build(s.zoom, kit: Kit.neutral(dark: true), window: Vec2(1000, 700), reducedMotion: true)
            )
        }
        previewRt.frame(at: 0)
        previewRt.checkLiveOnly(false)
        previewRt.update(at: 0.1) { s, tx in
            s.zoom.zoomIn(tx: &tx)
            s.zoom.zoomIn(tx: &tx)
        }
        previewRt.frame(at: 0.1)
        #expect(previewRt.state.zoom.isZoomed)
        let prevStart = rectOf(previewRt, "picture")

        let prevBuildsBeforeDown = previewRt.state.builds.value
        previewRt.pointerDown(at: Vec2(500, 350), at: 1.0)
        previewRt.frame(at: 1.0)
        #expect(previewRt.state.builds.value == prevBuildsBeforeDown + 1)
        #expect(previewRt.currentCursor() == .grabbing)

        let prevBuildsAfterDown = previewRt.state.builds.value
        let prevSkipsBeforeDrag = previewRt.liveOnlyEvents
        previewRt.pointerMove(to: Vec2(525, 365), at: 1.01)
        previewRt.frame(at: 1.01)
        previewRt.pointerMove(to: Vec2(560, 380), at: 1.02)
        previewRt.frame(at: 1.02)
        #expect(previewRt.state.builds.value == prevBuildsAfterDown)
        #expect(previewRt.liveOnlyEvents == prevSkipsBeforeDrag + 2)
        let prevAfterDrag = rectOf(previewRt, "picture")
        #expect(approx4(prevAfterDrag, [prevStart[0] + 60, prevStart[1] + 30, prevStart[2], prevStart[3]]))

        previewRt.pointerUp(at: Vec2(560, 380), at: 1.03)
        previewRt.frame(at: 1.03)
        #expect(previewRt.currentCursor() == .grab)

        let prevBuildsBeforeWheel = previewRt.state.builds.value
        let prevSkipsBeforeWheel = previewRt.liveOnlyEvents
        previewRt.wheelEvent(WheelEvent(dx: -20, dy: -10, x: 500, y: 350), now: 1.04)
        previewRt.frame(at: 1.04)
        #expect(previewRt.state.builds.value == prevBuildsBeforeWheel)
        #expect(previewRt.liveOnlyEvents == prevSkipsBeforeWheel + 1)
        let prevAfterWheel = rectOf(previewRt, "picture")
        #expect(approx4(prevAfterWheel, [prevStart[0] + 40, prevStart[1] + 20, prevStart[2], prevStart[3]]))
    }
}
