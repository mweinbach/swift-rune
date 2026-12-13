import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Public image zoom and stage engines")
struct ImageZoomEngineTests {
    let image = Vec2(1_600, 1_200)
    let pane = Vec2(400, 300)
    let center = Vec2(200, 150)

    private func near(_ a: Vec2, _ b: Vec2, within tolerance: Float = 0.001) -> Bool {
        abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }

    private func near(_ a: [Float], _ b: [Float]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.001 }
    }

    @Test func previewActualSizeAndPanClamps() {
        var zoom = ImageZoom()
        var tx = Tx()
        zoom.setReducedMotion(true)
        #expect(zoom.scale == 1 && zoom.minScale == 1 && zoom.maxScale == 1)
        #expect(!zoom.canZoomIn && !zoom.canZoomOut)
        #expect(zoom.offset == .zero && zoom.panLive.get() == .zero)
        #expect(zoom.measuredSize == nil)
        let (body, fitted) = zoom.measure(window: Vec2(800, 600), natural: image, band: 56)
        #expect(body == [24, 56, 752, 488])
        let ratio: Float = 464 / 1200
        #expect(near(fitted, Vec2(1600 * ratio, 1200 * ratio)))
        #expect(zoom.canZoomIn && !zoom.canZoomOut)
        let base = zoom.imageBaseRect(body: body, fitted: fitted)
        #expect(near(base, [(body[2] - fitted.x) / 2, (body[3] - fitted.y) / 2, fitted.x, fitted.y]))
        let middle = Vec2(body[2] / 2, body[3] / 2)
        #expect(zoom.hitsImage(middle))
        #expect(!zoom.hitsImage(.zero))
        zoom.actualSize(tx: &tx)
        #expect(zoom.level == 100)
        #expect(abs(zoom.scale - 1 / ratio) < 0.0001)
        zoom.panBy(Vec2(5_000, -5_000), tx: &tx)
        let expected = Vec2((image.x - body[2]) / 2, (body[3] - image.y) / 2)
        #expect(near(zoom.offset, expected))
        #expect(zoom.panLive.get() == zoom.offset)
        zoom.zoomAt(10_000, at: middle, tx: &tx)
        #expect(zoom.scale == zoom.maxScale)
        #expect(!zoom.canZoomIn && zoom.canZoomOut)
        zoom.zoomAt(0.1, at: middle, tx: &tx)
        #expect(zoom.scale == 1 && zoom.offset == .zero)
        zoom.zoomAt(3, at: Vec2(middle.x + 80, middle.y - 40), tx: &tx)
        #expect(zoom.offset.x < 0 && zoom.offset.y > 0)
        #expect(zoom.panLive.get() == zoom.offset)
        zoom.fit(tx: &tx)
        #expect(zoom.scale == 1 && zoom.offset == .zero && zoom.panLive.get() == .zero)
    }

    @Test func previewKeysWheelAndBrowserPinch() {
        var zoom = ImageZoom(reducedMotion: true)
        var tx = Tx()
        let (body, _) = zoom.measure(window: Vec2(800, 600), natural: image, band: 56)
        let plus = KeyEvent(key: .command("="), mods: Mods(cmd: true))
        #expect(zoom.key(plus, tx: &tx) == false)
        #expect(zoom.isZoomed)
        #expect(zoom.key(KeyEvent(key: .escape), tx: &tx) == false)
        #expect(!zoom.isZoomed)
        #expect(zoom.key(KeyEvent(key: .escape), tx: &tx) == true)
        let x = body[2] / 2
        let y = body[3] / 2
        #expect(zoom.magnify(MagnifyEvent(delta: 0.05, x: x, y: y, wheel: true), tx: &tx))
        #expect(abs(zoom.scale - expf(0.1)) < 1e-5)
        #expect(zoom.magnify(MagnifyEvent(delta: 0.5, x: x, y: y), tx: &tx))
        #expect(zoom.wheel(WheelEvent(dx: 25, dy: -15, x: x, y: y), tx: &tx))
        #expect(zoom.panLive.get() == zoom.offset)
    }

    @Test func previewEnlargementReclampsScaleOffsetAndDestination() {
        let square = Vec2(2000, 2000)
        var zoom = ImageZoom(reducedMotion: true)
        var tx = Tx()
        let (small, _) = zoom.measure(window: Vec2(140, 124), natural: square, band: 0)
        let at = Vec2(small[2] / 2, small[3] / 2)
        zoom.zoomAt(20, at: at, tx: &tx)
        #expect(zoom.scale == 20)
        zoom.measure(window: Vec2(2200, 2200), natural: square, band: 0)
        #expect(zoom.scale == 8 && zoom.glide.goal.scale == 8)
        #expect(!zoom.canZoomIn && zoom.canZoomOut)
        zoom.zoomOut(tx: &tx)
        #expect(zoom.scale < 7)
        zoom.measure(window: Vec2(140, 124), natural: square, band: 0)
        zoom.zoomAt(1000, at: at, tx: &tx)
        zoom.panBy(Vec2(10_000, -10_000), tx: &tx)
        #expect(zoom.offset.x > 7900 && zoom.offset.y < -7900)
        let (large, fitted) = zoom.measure(window: Vec2(2200, 2200), natural: square, band: 0)
        let limit = Vec2((8 * fitted.x - large[2]) / 2, (large[3] - 8 * fitted.y) / 2)
        #expect(zoom.scale == 8)
        #expect(near(zoom.offset, limit))
        #expect(zoom.panLive.get() == zoom.offset)
    }

    @Test func clampOnlyStopsAxesOutsideCurrentBounds() {
        var motion = ImageZoomGlide(view: ZoomView(scale: 9, x: 400, y: 20))
        motion.scale.velocity = 100
        motion.x.velocity = 20
        motion.y.velocity = 5
        motion.setTarget(ZoomView(scale: 4, x: 500, y: -900))
        motion.clamp(ZoomBounds(width: 100, height: 120, viewportWidth: 200, viewportHeight: 300, maxScale: 8))
        #expect(motion.shown == ZoomView(scale: 8, x: 300, y: 20))
        #expect(motion.goal == ZoomView(scale: 4, x: 100, y: -90))
        #expect(motion.scale.velocity == 0 && motion.x.velocity == 0)
        #expect(motion.y.velocity == 5)
    }

    @Test func stageActualSizePanAndZoomClamps() {
        var stage = StageZoom()
        var tx = Tx()
        let base = stage.measure(size: pane, natural: image, grows: false)
        #expect(near(base, [32, 24, 336, 252]))
        #expect(stage.baseRect() == base && stage.rect() == base)
        #expect(stage.scale == 1 && stage.level == 21)
        #expect(stage.offset == .zero && stage.panLive.get() == .zero)
        #expect(!stage.isPanning && stage.canZoomIn && stage.canZoomOut)
        stage.zoomIn(tx: &tx)
        #expect(abs(stage.scale - 1.25) < 1e-5)
        stage.zoomOut(tx: &tx)
        #expect(abs(stage.scale - 1) < 1e-5)
        stage.actualSize(tx: &tx)
        #expect(stage.level == 100 && stage.isZoomed)
        #expect(abs(stage.scale - 1 / 0.21) < 1e-4)
        stage.panBy(Vec2(5000, -5000), tx: &tx)
        #expect(near(stage.offset, Vec2(632, -474)))
        #expect(stage.panLive.get() == stage.offset)
        let b = stage.baseRect()
        let r = stage.rect()
        #expect(abs(b[0] + stage.offset.x - r[0]) < 0.001)
        #expect(abs(b[1] + stage.offset.y - r[1]) < 0.001)
        stage.zoomAt(10_000, at: center, tx: &tx)
        #expect(stage.scale == stage.maxZoom())
        #expect(!stage.canZoomIn && stage.canZoomOut)
        stage.zoomAt(0.001, at: center, tx: &tx)
        #expect(stage.scale == stage.minZoom())
        #expect(stage.canZoomIn && !stage.canZoomOut)
        stage.fit(tx: &tx)
        #expect(stage.scale == 1 && stage.panLive.get() == .zero)
    }

    @Test func stageGrowthAndInvalidDimensions() {
        var stage = StageZoom()
        let icon = Vec2(100, 100)
        let regular = stage.measure(size: pane, natural: icon, grows: false)
        #expect(regular == [150, 100, 100, 100])
        let grown = stage.measure(size: pane, natural: icon, grows: true)
        #expect(near(grown, [74, 24, 252, 252]))
        var tx = Tx()
        stage.actualSize(tx: &tx)
        #expect(stage.level == 100)
        let safe = stage.measure(size: Vec2(.nan, -20), natural: Vec2(0, .infinity), grows: true)
        #expect(safe.allSatisfy { $0.isFinite })
        #expect(stage.minZoom().isFinite && stage.maxZoom().isFinite)
        let preview = ImageZoom()
        let (body, size) = preview.measure(window: Vec2(.infinity, .nan), natural: Vec2(.nan, 0), band: -.infinity)
        #expect(body == [8, 0, 1, 1] && size == Vec2(1, 1))
    }

    @Test func stageResizeReclampsScaleAndPan() {
        var stage = StageZoom()
        let square = Vec2(2000, 2000)
        var tx = Tx()
        stage.measure(size: Vec2(148, 148), natural: square, grows: false)
        stage.zoomAt(20, at: Vec2(74, 74), tx: &tx)
        stage.panBy(Vec2(10_000, -10_000), tx: &tx)
        #expect(near(stage.offset, Vec2(950, -950)))
        stage.measure(size: Vec2(298, 298), natural: square, grows: false)
        #expect(stage.scale == 8 && !stage.canZoomIn && stage.canZoomOut)
        #expect(near(stage.offset, Vec2(875, -875)))
        #expect(stage.panLive.get() == stage.offset)
        stage.measure(size: Vec2(148, 148), natural: square, grows: false)
        stage.zoomAt(20, at: Vec2(74, 74), tx: &tx)
        #expect(stage.scale == 20)
        stage.measure(size: Vec2(2048, 2048), natural: square, grows: false)
        #expect(stage.scale == 8 && !stage.canZoomIn)
        #expect(stage.panLive.get() == stage.offset)
    }

    @Test func tinyPositiveFitRatiosStillReachOneHundredPercent() {
        let huge = Vec2(1e10, 1e10)
        var preview = ImageZoom(reducedMotion: true)
        var stage = StageZoom()
        var tx = Tx()
        let (body, fitted) = preview.measure(window: pane, natural: huge, band: 0)
        stage.measure(size: pane, natural: huge, grows: false)
        preview.actualSize(tx: &tx)
        stage.actualSize(tx: &tx)
        #expect(preview.level == 100 && preview.scale.isFinite)
        #expect(stage.level == 100 && stage.scale.isFinite)
        #expect(abs(stage.scale - stage.maxZoom()) / stage.maxZoom() < 1e-5)
        #expect(!stage.canZoomIn)
        for rect in [preview.imageBaseRect(body: body, fitted: fitted), stage.rect()] {
            for side in rect[2...3] { #expect(abs(side - 1e10) / 1e10 < 1e-5) }
        }
    }

    @Test func automaticObservationRejectsJitterAndPreservesLastUsefulBounds() {
        var preview = ImageZoom(reducedMotion: true)
        var stage = StageZoom()
        var tx = Tx()
        func observe(_ size: Vec2, expected: Vec2?) {
            let rect: [Float] = [10, 10, size.x, size.y]
            preview.observeLayout(rect, tx: &tx)
            stage.observeLayout(rect, tx: &tx)
            #expect(preview.measuredSize == expected)
            #expect(stage.measuredSize == expected)
        }
        observe(.zero, expected: nil)
        observe(Vec2(10, .nan), expected: nil)
        observe(pane, expected: pane)
        observe(Vec2(400.5, 299.5), expected: pane)
        observe(Vec2(400, -.infinity), expected: pane)
        observe(image, expected: image)
        preview.reset()
        stage.reset(tx: &tx)
        #expect(preview.measuredSize == image && stage.measuredSize == image)
    }

    @Test func invalidWheelMagnifyPanAndZoomLeaveBothEnginesUntouched() {
        var preview = ImageZoom(reducedMotion: true)
        var stage = StageZoom()
        var tx = Tx()
        _ = preview.measure(window: pane, natural: image)
        stage.measure(size: pane, natural: image, grows: false)
        preview.zoomAt(3, at: center, tx: &tx)
        stage.zoomAt(3, at: center, tx: &tx)
        let savedPreview = preview
        let savedStage = stage
        let cmd = Mods(cmd: true)
        for bad: Float in [.nan, .infinity, -.infinity] {
            for event in [
                WheelEvent(dx: bad, dy: 10), WheelEvent(dx: 10, dy: bad),
                WheelEvent(dx: 0, dy: bad, mods: cmd, x: 200, y: 150),
                WheelEvent(dx: 0, dy: 10, mods: cmd, x: bad, y: 150),
                WheelEvent(dx: 0, dy: 10, mods: cmd, x: 200, y: bad),
            ] {
                #expect(preview.wheel(event, tx: &tx))
                #expect(stage.wheel(event, tx: &tx))
            }
            for event in [
                MagnifyEvent(delta: bad, x: 200, y: 150), MagnifyEvent(delta: 0.2, x: bad, y: 150),
                MagnifyEvent(delta: 0.2, x: 200, y: bad),
            ] {
                #expect(preview.magnify(event, tx: &tx))
                #expect(stage.magnify(event, tx: &tx))
            }
            preview.panBy(Vec2(1, bad), tx: &tx)
            stage.panBy(Vec2(bad, 1), tx: &tx)
            preview.zoomAt(.nan, at: center, tx: &tx)
            stage.zoomAt(.nan, at: center, tx: &tx)
            preview.zoomAt(2, at: Vec2(bad, 0), tx: &tx)
            stage.zoomAt(2, at: Vec2(0, bad), tx: &tx)
            #expect(preview == savedPreview && stage == savedStage)
            #expect(preview.panLive.get() == preview.offset)
            #expect(stage.panLive.get() == stage.offset)
        }
        preview.zoomIn(tx: &tx)
        stage.zoomOut(tx: &tx)
        #expect(savedPreview.scale == 3 && savedStage.scale == 3)
        #expect(preview.scale != savedPreview.scale && stage.scale != savedStage.scale)
    }
}
