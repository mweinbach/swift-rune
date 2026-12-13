import Rune
import RuneKit
import Testing

@Suite("Image zoom in dynamically sized panes")
struct ImageZoomAutomaticTests {
    private final class Builds { var count = 0 }
    private struct App {
        var stage = StageZoom()
        var preview = ImageZoom()
        var sidebar: Float = 200
        var header: Float = 100
        var ratio: Float = 0.4
        var closed = false
        let builds = Builds()
    }

    private func rect(_ rt: Runtime<App>, _ key: String) throws -> [Float] {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }?.rect)
    }

    private func near(_ a: [Float], _ b: [Float]) -> Bool {
        a.count == 4 && b.count == 4 && (0..<4).allSatisfy { abs(a[$0] - b[$0]) < 0.5 }
    }

    private func report(_ rt: Runtime<App>, at time: Double) {
        rt.frame(at: time)
        rt.frame(at: time + 1 / 60)
    }

    private func checkSettled(_ rt: Runtime<App>, at time: Double) {
        let builds = rt.state.builds.count
        for i in 0..<3 { rt.frame(at: time + Double(i) / 60) }
        #expect(rt.state.builds.count == builds)
    }

    private func checkScaleChange(_ rt: Runtime<App>, viewport: Vec2, at time: Double) {
        let builds = rt.state.builds.count
        rt.setViewport(viewport, pixelScale: 2)
        report(rt, at: time)
        #expect(rt.state.builds.count == builds)
        #expect(rt.liveOnlyWarnings.isEmpty)
    }

    @Test func stageFitsFlexPaneAndPansWithoutARebuild() throws {
        let rt = Runtime<App>(state: App(), viewport: Vec2(600, 300)) { s, _ in
            s.builds.count += 1
            let stage = Stage(\App.stage, natural: Vec2(1600, 1200), image: el().key("picture").bg(.white))
                .buildAuto(s.stage, kit: .neutral(dark: true))
            return row().wFull().hFull().child(el().key("sidebar").w(s.sidebar).hFull()).child(stage)
        }
        report(rt, at: 0)
        #expect(rt.state.stage.measuredSize == Vec2(400, 300))
        #expect(try near(rect(rt, "artifact-stage"), [200, 0, 400, 300]))
        #expect(try near(rect(rt, "picture"), [232, 24, 336, 252]))
        checkSettled(rt, at: 0.1)
        checkScaleChange(rt, viewport: Vec2(600, 300), at: 0.2)
        rt.update(at: 0.3) { s, tx in
            s.sidebar = 300
            tx.instant()
        }
        report(rt, at: 0.3)
        #expect(rt.state.stage.measuredSize == Vec2(300, 300))
        #expect(try near(rect(rt, "picture"), [324, 55.5, 252, 189]))
        checkSettled(rt, at: 0.4)
        rt.update(at: 0.5) { s, tx in s.stage.zoomBy(2, tx: &tx) }
        rt.frame(at: 0.5)
        let start = try rect(rt, "picture")
        let builds = rt.state.builds.count
        rt.checkLiveOnly(false)
        rt.wheel(WheelEvent(dx: 25, dy: -15), at: Vec2(450, 150), now: 0.6)
        rt.frame(at: 0.6)
        #expect(rt.state.builds.count == builds)
        #expect(try near(rect(rt, "picture"), [start[0] + 25, start[1] - 15, start[2], start[3]]))
    }

    @Test func stageRemeasuresInsideSplitPane() throws {
        let rt = Runtime<App>(state: App(), viewport: Vec2(1000, 400)) { s, _ in
            s.builds.count += 1
            let k = Kit.neutral(dark: true)
            let stage = Stage(\App.stage, natural: Vec2(1600, 1200), image: el().key("picture").bg(.white))
                .buildAuto(s.stage, kit: k)
            let split = SplitPane.horizontal(s.ratio, el().key("left"), stage).key("doc-split").build(k)
            return el().wFull().hFull().child(split)
        }
        report(rt, at: 0)
        let initial = try #require(rt.state.stage.measuredSize)
        let pane = try rect(rt, "artifact-stage")
        #expect(abs(initial.x - pane[2]) < 0.5 && abs(initial.y - pane[3]) < 0.5)
        checkSettled(rt, at: 0.1)
        rt.update(at: 0.2) { s, tx in
            s.ratio = 0.6
            tx.instant()
        }
        report(rt, at: 0.2)
        let size = try #require(rt.state.stage.measuredSize)
        let smaller = try rect(rt, "artifact-stage")
        #expect(size.x < initial.x - 100)
        #expect(abs(size.x - smaller[2]) < 0.5 && abs(size.y - smaller[3]) < 0.5)
        checkSettled(rt, at: 0.3)
    }

    @Test func previewRemeasuresAndPreservesMeasuredSizeAcrossReset() throws {
        let rt = Runtime<App>(state: App(), viewport: Vec2(800, 600)) { s, _ in
            s.builds.count += 1
            let preview = Preview(\App.preview, natural: Vec2(1600, 1200), image: el().key("picture").bg(.white))
                .buildAuto(s.preview, kit: .neutral(dark: true), reducedMotion: true)
            return col().wFull().hFull().child(el().key("header").wFull().h(s.header)).child(preview)
        }
        report(rt, at: 0)
        #expect(rt.state.preview.measuredSize == Vec2(800, 500))
        #expect(try near(rect(rt, ImageZoomKeys.preview), [0, 100, 800, 500]))
        let original = try rect(rt, "picture")
        #expect(original[2] > 300 && original[3] > 200)
        checkSettled(rt, at: 0.1)
        checkScaleChange(rt, viewport: Vec2(800, 600), at: 0.2)
        rt.update(at: 0.3) { s, tx in
            s.header = 220
            tx.instant()
        }
        report(rt, at: 0.3)
        #expect(rt.state.preview.measuredSize == Vec2(800, 380))
        let shrunk = try rect(rt, "picture")
        #expect(shrunk[3] < original[3] - 50)
        checkSettled(rt, at: 0.4)
        rt.update(at: 0.5) { s, tx in s.preview.zoomIn(tx: &tx) }
        rt.frame(at: 0.5)
        #expect(rt.state.preview.isZoomed)
        rt.update(at: 0.6) { s, tx in
            s.preview.reset()
            tx.instant()
        }
        rt.frame(at: 0.6)
        #expect(!rt.state.preview.isZoomed)
        #expect(rt.state.preview.measuredSize == Vec2(800, 380))
        #expect(try near(rect(rt, "picture"), shrunk))
    }

    @Test func previewEngineWorksWithCustomChrome() throws {
        let rt = Runtime<App>(state: App(), viewport: Vec2(800, 600)) { s, _ in
            s.builds.count += 1
            s.preview.setReducedMotion(true)
            let (body, fit) = s.preview.measure(window: Vec2(800, 600), natural: Vec2(1600, 1200), band: 48)
            let r = s.preview.imageBaseRect(body: body, fitted: fit)
            let image: El<App> = el().key("picture").absolute(x: r[0], y: r[1]).size(r[2], r[3])
                .liveOffset(s.preview.panLive.binding).bg(.white).instantChanges()
            let gestures: El<App> = el().key("gestures").absolute(x: body[0], y: body[1]).size(body[2], body[3])
                .onDrag { s, d, tx in
                    if s.preview.press(d, onBody: true, tx: &tx) { s.closed = true }
                }
                .onWheel { s, ev, tx in s.preview.wheel(ev, tx: &tx) }
                .onMagnify { s, ev, tx in s.preview.magnify(ev, tx: &tx) }
                .child(image)
            return el().key(ImageZoomKeys.preview).wFull().hFull().focusable(true)
                .onKey { s, ev, tx in
                    if ev.key == .arrowRight {
                        s.preview.panBy(Vec2(30, -20), tx: &tx)
                        return true
                    }
                    guard let close = s.preview.key(ev, tx: &tx) else { return false }
                    if close { s.closed = true }
                    return true
                }.child(gestures)
        }
        rt.frame(at: 0)
        #expect(rt.state.preview.canZoomIn && !rt.state.preview.canZoomOut)
        rt.update(at: 0.1) { s, tx in
            tx.focus(ImageZoomKeys.preview)
            s.preview.actualSize(tx: &tx)
        }
        rt.frame(at: 0.1)
        #expect(rt.state.preview.level == 100)
        let before = try rect(rt, "picture")
        let builds = rt.state.builds.count
        rt.checkLiveOnly(false)
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 0.2)
        rt.frame(at: 0.2)
        #expect(rt.state.builds.count == builds)
        #expect(try near(rect(rt, "picture"), [before[0] + 30, before[1] - 20, before[2], before[3]]))
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.3)
        rt.frame(at: 0.3)
        #expect(!rt.state.preview.isZoomed && !rt.state.closed)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.4)
        rt.frame(at: 0.4)
        #expect(rt.state.closed)
    }

    @Test func stageEngineWorksWithCustomChrome() throws {
        let rt = Runtime<App>(state: App(), viewport: Vec2(400, 300)) { s, _ in
            s.builds.count += 1
            let r = s.stage.measure(size: Vec2(400, 300), natural: Vec2(1600, 1200), grows: false)
            let cursor: Cursor = s.stage.isZoomed ? (s.stage.isPanning ? .grabbing : .grab) : .default
            let image: El<App> = el().key("picture").absolute(x: r[0], y: r[1]).size(r[2], r[3])
                .liveOffset(s.stage.panLive.binding).cursor(cursor).bg(.white)
                .onDrag { s, d, tx in s.stage.drag(d, tx: &tx) }
            return el().key("custom-stage").wFull().hFull().focusable(true).clipSoft(0)
                .onKey { s, ev, tx in
                    guard ev.key == .arrowRight else { return false }
                    s.stage.panBy(Vec2(40, -25), tx: &tx)
                    return true
                }
                .onWheel { s, ev, tx in s.stage.wheel(ev, tx: &tx) }
                .onMagnify { s, ev, tx in s.stage.magnify(ev, tx: &tx) }
                .child(image)
        }
        rt.frame(at: 0)
        #expect(try near(rect(rt, "picture"), [32, 24, 336, 252]))
        rt.update(at: 0.1) { s, tx in
            tx.focus("custom-stage")
            s.stage.zoomAt(2, at: Vec2(200, 150), tx: &tx)
        }
        rt.frame(at: 0.1)
        #expect(try near(rect(rt, "picture"), [-136, -102, 672, 504]))
        let builds = rt.state.builds.count
        rt.checkLiveOnly(false)
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 0.2)
        rt.frame(at: 0.2)
        #expect(rt.state.builds.count == builds)
        #expect(try near(rect(rt, "picture"), [-96, -127, 672, 504]))
        rt.update(at: 0.3) { s, tx in s.stage.fit(tx: &tx) }
        rt.frame(at: 0.3)
        #expect(!rt.state.stage.isZoomed)
        #expect(try near(rect(rt, "picture"), [32, 24, 336, 252]))
    }
}
