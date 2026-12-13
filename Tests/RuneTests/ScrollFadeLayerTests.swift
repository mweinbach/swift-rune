import RuneMotion
import RuneRef
import Testing
@testable import Rune

@MainActor
struct ScrollFadeLayerTests {
    private func runtime(_ fade: ScrollFade, scale: Float = 1, nested: Bool = false,
                         cache: Bool = false, isolateHeader: Bool = false) -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: scale) { _, _ in
            let header: El<Void> = el().key("header").wFull().h(32).shrink(0)
                .bg(Color(r: 0, g: 0, b: 1, a: 1)).stickyTop(0)
            let body: El<Void> = el().key("rows").wFull().h(450).shrink(0).bg(.white)
            var list: El<Void> = col().key("vp").size(200, 200).scrollY().scrollFade(fade)
            if nested {
                var wrapper: El<Void> = col().key("wrapper").wFull().shrink(0).child(header).child(body)
                if isolateHeader { wrapper = wrapper.blur(2) }
                list = list.child(wrapper)
            } else {
                list = list.child(header).child(body)
            }
            return cache ? el().key("cache").size(200, 200).cache().child(list) : list
        }
        rt.setSystemReducedTransparency(false)
        return rt
    }

    private func scrolled(_ rt: Runtime<Void>, y: Float = 90, at time: Double = 0.1) -> RenderFrame {
        rt.update { _, tx in tx.scrollToInstant("vp", x: 0, y: y) }
        return rt.renderFrame(at: time)
    }

    @Test func rampAndFeatherScaleInDevicePixels() throws {
        let rt = runtime(.strength(48).fullAt(20).blur(8).withEnd(.strength(16)), scale: 2)
        #expect(rt.renderFrame(at: 0).layerScrollFadeBlurs.isEmpty)
        let half = try #require(scrolled(rt, y: 10).layerScrollFadeBlurs.first)
        #expect(half.edges[1] == .init(stripWidthPx: 96, sigmaEdgePx: 8))
        #expect(!half.edges[3].isActive)
        let frame = scrolled(rt, y: 60, at: 0.2)
        let full = try #require(frame.layerScrollFadeBlurs.first)
        #expect(full.edges[1].sigmaEdgePx == 16)
        #expect(frame.instances[Int(full.layerInstance)].uv == packU64ToFloat4(full.stateHash))
        rt.setSystemReducedTransparency(true)
        let reduced = rt.renderFrame(at: 0.3)
        #expect(reduced.layerScrollFadeBlurs.isEmpty)
        #expect(reduced.instances.contains { unpackFade($0.fade).width.y == 96 })
        let feather = runtime(.feather(40).blur(10).withEnd(.feather(20)))
        #expect(feather.renderFrame(at: 0).layerScrollFadeBlurs.isEmpty)
        let draw = try #require(scrolled(feather, y: 20).layerScrollFadeBlurs.first)
        #expect(draw.edges[1] == .init(stripWidthPx: 20, sigmaEdgePx: 5))
    }

    @Test func nestedStickyRangeAndIsolatedGroup() throws {
        let fade = ScrollFade.strength(48).blur(7.7).withEnd(.strength(16))
        let rt = runtime(fade, nested: true)
        _ = rt.renderFrame(at: 0)
        let frame = scrolled(rt)
        let draw = try #require(frame.layerScrollFadeBlurs.first)
        #expect(draw.exemptRanges.count == 1)
        let range = try #require(draw.exemptRanges.first)
        #expect(range.edgeMask == 1 << 1)
        #expect(range.start > draw.layerInstance)
        #expect(range.end > range.start)
        let headerInk = Color(r: 0, g: 0, b: 1, a: 1).simd4(srgb: frame.srgbBlend)
        #expect(frame.instances[Int(range.start)..<Int(range.end)].contains { $0.fill == headerInk })
        #expect(frame.instances[Int(draw.layerInstance)].uv == packU64ToFloat4(draw.stateHash))
        var shifted = draw
        shifted.shiftInstances(from: 0, by: 4)
        #expect(shifted.exemptRanges.first?.start == range.start + 4)
        #expect(shifted.stateHash != draw.stateHash)
        shifted.rebase(to: draw.layerInstance)
        #expect(shifted == draw)
        let isolated = runtime(fade, nested: true, isolateHeader: true)
        _ = isolated.renderFrame(at: 0)
        let grouped = try #require(scrolled(isolated).layerScrollFadeBlurs.first)
        #expect(grouped.exemptRanges.isEmpty)
    }

    @Test func cachedAndSnapshotKeepAlphaFade() {
        let fade = ScrollFade.strength(48).blur(7.7)
        func viewport(cached: Bool) -> Runtime<Void> {
            let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
                var list: El<Void> = col().key("vp").size(200, 200).scrollY().scrollFade(fade)
                for i in 0..<15 {
                    list = list.child(el().key("row-\(i)").wFull().h(30).shrink(0).bg(.white))
                }
                return cached ? el().key("cached").size(200, 200).cache().child(list) : list
            }
            rt.setSystemReducedTransparency(false)
            return rt
        }
        let cached = viewport(cached: true)
        _ = cached.renderFrame(at: 0)
        let frame = scrolled(cached)
        #expect(frame.instances.contains { $0.params.y == KIND_LAYER && $0.params.w == 1 })
        #expect(frame.layerScrollFadeBlurs.isEmpty)
        #expect(frame.instances.contains { unpackFade($0.fade).width.y == 48 })
        // Sticky descendants reject reusable cache layers, so the
        // viewport still owns its progressive blur in that case.
        let sticky = runtime(fade, cache: true)
        _ = sticky.renderFrame(at: 0)
        #expect(scrolled(sticky).layerScrollFadeBlurs.count == 1)
        let rt = viewport(cached: false)
        _ = rt.renderFrame(at: 0)
        rt.update { _, tx in tx.scrollToInstant("vp", x: 0, y: 80) }
        let capture = rt.frameSnapshot(at: 0.1).snapshot
        #expect(capture.diagnostics.contains(.init(feature: "soft_clip", elementKey: "vp")))
    }

    @Test func directHeaderAndScaledCapture() throws {
        let rt = runtime(.strength(48).blur(7.7).withEnd(.strength(16)))
        _ = rt.renderFrame(at: 0)
        let frame = scrolled(rt)
        let draw = try #require(frame.layerScrollFadeBlurs.first)
        #expect(draw.exemptRanges.isEmpty)
        let plain = runtime(.strength(48).withEnd(.strength(16)))
        _ = plain.renderFrame(at: 0)
        _ = scrolled(plain)
        #expect(rt.elements().map(\.path) == plain.elements().map(\.path))
        #expect(rt.elements().map(\.rect) == plain.elements().map(\.rect))
        for y: Float in [16, 40, 120, 192] {
            let picked = try #require(rt.elementAt(100, y))
            #expect(picked == plain.elementAt(100, y))
        }
        let scene = CpuBootScene(frame: frame)
        #expect(NeedsGpu.scrollFadeBlur.isDegradable)
        #expect(NeedsGpu.scrollFadeBlur.name == "ScrollFadeBlur")
        #expect(scene.needsGpu() == .scrollFadeBlur)
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 200, height: 200)
        #expect(throws: NeedsGpu.scrollFadeBlur) { try painter.paint(scene, into: &target) }
        _ = try painter.paint(scene.degraded(), into: &target)
        let scaled = try rt.paintAtScale(2).get()
        let zoom = try #require(scaled.layerScrollFadeBlurs.first)
        #expect(abs(zoom.edges[1].sigmaEdgePx - 15.4) < 0.001)
        let capture = try rt.prepareSubtreeCapture("vp").get()
        #expect(capture.layerScrollFadeBlurs.count == 1)
        #expect(rt.renderFrame(at: 0.2).layerScrollFadeBlurs == [draw])
    }
}
