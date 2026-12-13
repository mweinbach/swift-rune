// crates/rune/src/runtime/tests/matched_clip_fade.rs
import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Matched flights retain the visible clip and transfer curve")
struct MatchedClipFadeTests {
    private struct Gallery {
        var open = false
        var rematch = false
        var other = false
    }
    private static let source: [(Float, Float)] = [(0.25, 0), (0.5, 0.05), (0.75, 0.95)]
    private static let other: [(Float, Float)] = [(0.25, 0.90), (0.5, 0.95), (0.75, 0.98)]
    private func gallery(other: Bool, scale: Float = 1, animateOther: Bool = false) -> Runtime<Gallery> {
        let rt = Runtime(state: Gallery(other: other), viewport: Vec2(400, 300), pixelScale: scale) { state, _ in
            var root: El<Gallery> = el().key("root").size(400, 300).bg(.black)
            func pic(_ name: String, _ width: Float, _ height: Float) -> El<Gallery> {
                el().key(name).matched("picture").size(width, height).bg(Color(r: 1, g: 0, b: 0, a: 1))
            }
            if !state.open {
                let content: El<Gallery> = col().key("stop-content").wFull()
                    .child(el().wFull().h(100)).child(pic("pic-src", 280, 120)).child(el().wFull().h(300))
                let vp: El<Gallery> = col().key("stop-vp").absolute(x: 60, y: 60).size(280, 200)
                    .scrollY(stickBottom: false).scrollFade(.feather(40).stops(Self.source)).child(content)
                return root.child(vp)
            }
            if state.other {
                let strip: El<Gallery> = el().wFull().h(360).bg(Color(r: 0, g: 1, b: 0, a: 1))
                let other: El<Gallery> = col().key("other-vp").instantEntrances(!animateOther).absolute(x: 0, y: 60).size(80, 200)
                    .scrollY(stickBottom: false).scrollFade(.feather(40).stops(Self.other))
                    .child(col().key("other-content").wFull().child(strip))
                root = root.child(other)
            }
            return root.child(state.rematch ? pic("open-2", 260, 280).absolute(x: 120, y: 10)
                                            : pic("open", 300, 300).absolute(x: 100, y: 0))
        }
        rt.setSrgbBlend(true, at: 0)
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0) { _, tx in tx.instant(); tx.scrollToInstant("stop-vp", x: 0, y: 110) }
        _ = rt.renderFrame(at: 1.0 / 60)
        _ = rt.renderFrame(at: 0.5)
        return rt
    }

    private func red(_ frame: RenderFrame) throws -> RenderInstance {
        try #require(frame.instances.first { $0.primitiveKind == .rect && $0.fill.x > 0.9 && $0.fill.y < 0.01 })
    }

    @Test(arguments: [Float(1), 1.3, 2])
    func stopCurveSurvivesUnmountAndReleasesAtLanding(_ scale: Float) throws {
        let rt = gallery(other: false, scale: scale)
        let rest = rt.renderFrame(at: 0.5)
        #expect(rest.fadeStops != .zero)
        let src = try red(rest)
        #expect(src.fade.z & 0x8000 != 0)
        rt.update(at: 0.5) { state, _ in state.open = true }
        let first = rt.renderFrame(at: 0.5)
        #expect(!rt.activeFlightIds.isEmpty)
        #expect(first.fadeStops == rest.fadeStops)
        #expect(first.instances.allSatisfy { $0.layerFadeStops == nil })
        let start = try red(first)
        #expect(start.fade.z & 0x8000 != 0)
        #expect(unpackFade(start.fade).width.y >= scale * 39)
        var previous = Float.infinity
        for step in 0...180 {
            let frame = rt.renderFrame(at: 0.5 + Double(step) / 60)
            let sample = try red(frame)
            let width = unpackFade(sample.fade).width.y
            #expect(width <= previous + 0.05)
            previous = width
            if rt.activeFlightIds.isEmpty {
                #expect(frame.fadeStops == .zero)
                #expect(sample.fade == .zero)
                return
            }
        }
        Issue.record("Flight never landed")
    }

    @Test func mountedViewportOwnsCurveBeforeItsFirstVisibleFrame() throws {
        let rt = gallery(other: true, animateOther: true)
        let original = rt.fadeStops()
        rt.update(at: 0.5) { state, _ in state.open = true }
        let first = rt.renderFrame(at: 0.5)
        #expect(first.fadeStops == packFadeStops(Self.other.map { ScrollFadeStop($0.0, $0.1) }))
        #expect(first.instances.contains { $0.layerFadeStops == original })
        let child = try red(first)
        #expect(child.fade == .zero)
    }

    @Test func competingStopCurvesStayIndependentThroughRematch() throws {
        let rt = gallery(other: true)
        let original = rt.fadeStops()
        rt.update(at: 0.5) { state, _ in state.open = true }
        let first = rt.renderFrame(at: 0.5)
        #expect(first.fadeStops == packFadeStops(Self.other.map { ScrollFadeStop($0.0, $0.1) }))
        let layer = try #require(first.instances.first { $0.layerFadeStops == original })
        let child = try red(first)
        #expect(child.fade == .zero)
        let green = try #require(first.instances.first { $0.primitiveKind == .rect && $0.fill.y > 0.9 && $0.fill.x < 0.01 })
        #expect(green.fade.z & 0x8000_0000 != 0)
        let (width, offset) = unpackFade(layer.fade)
        #expect(width.y >= 39 && offset.y <= 0.02)
        let mid = Int(layer.clip.y + width.y * 0.45), high = Int(layer.clip.y + width.y * 0.8)
        let other = Int(green.clip.w - unpackFade(green.fade).width.w * 0.45)
        var target = CpuBootTarget(width: first.width, height: first.height)
        _ = try CpuBoot.paint(CpuBootScene(frame: first), into: &target, threads: 1)
        #expect(target.pixels[(mid * 400 + 200) * 4 + 2] <= 18)
        #expect(target.pixels[(high * 400 + 200) * 4 + 2] >= 240)
        #expect(target.pixels[(other * 400 + 20) * 4 + 1] >= 225)

        rt.update(at: 0.5) { state, _ in state.rematch = true }
        let next = rt.renderFrame(at: 0.5)
        #expect(next.fadeStops == first.fadeStops)
        let rematch = try #require(next.instances.first { $0.layerFadeStops == original })
        #expect(abs(unpackFade(rematch.fade).width.y - width.y) < 0.1)
        #expect(abs(rematch.clip.y - layer.clip.y) < 0.1)
        var landed = next
        for step in 1...180 {
            landed = rt.renderFrame(at: 0.5 + Double(step) / 60)
            if rt.activeFlightIds.isEmpty { break }
        }
        #expect(rt.activeFlightIds.isEmpty)
        #expect(landed.fadeStops == first.fadeStops)
        #expect(landed.instances.allSatisfy { $0.layerFadeStops == nil })
    }
}

extension MatchedClipFadeTests {
    @Test func staticLayerFieldsSurviveAnOpacityChange() {
        let stops = packFadeStops(Self.source.map { ScrollFadeStop($0.0, $0.1) })
        var layer = RenderInstance.beginLayer(bounds: .init(0, 0, 30, 20), clip: NO_CLIP).withFadeStops(stops)
        layer.scaleOpacity(0.5)
        #expect(layer.fill.w == 0.5)
        #expect(layer.layerFadeStops == stops)
        #expect(RenderInstance.endLayer().withFadeStops(stops).layerFadeStops == nil)
    }

    @Test func referenceKeepsBothCurves() throws {
        let rt = gallery(other: true)
        _ = rt.frame(at: 0.5)
        rt.update(at: 0.5) { state, _ in state.open = true }
        let frame = try RuneRef.render(rt.frame(at: 0.5))
        #expect(frame.pixel(x: 200, y: 78).x <= 20)
        #expect(frame.pixel(x: 200, y: 92).x >= 238)
        #expect(frame.pixel(x: 20, y: 241).y >= 223)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @MainActor @Test func hardwareKeepsBothCurves() throws {
        let rt = gallery(other: true)
        rt.update(at: 0.5) { state, _ in state.open = true }
        let renderer = try OffscreenGPURenderer()
        let frame = try renderer.renderOffscreen(rt.renderFrame(at: 0.5))
        #expect(frame.pixel(x: 200, y: 78).x <= 20)
        #expect(frame.pixel(x: 200, y: 92).x >= 238)
        #expect(frame.pixel(x: 20, y: 241).y >= 223)
    }
    #endif
}
