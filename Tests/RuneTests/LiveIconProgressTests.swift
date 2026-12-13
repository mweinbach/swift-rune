import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Live animated SVG progress")
struct LiveIconProgressTests {
    private let ramp = SVGIcon(
        viewBox: 24,
        body: #"<rect x="2" y="2" width="20" height="20" fill="currentColor"><animate attributeName="opacity" values="0.1;1.0" dur="0.4s" repeatCount="1" fill="freeze"/></rect>"#
    )

    private func uv(_ frame: RenderFrame) throws -> SIMD4<Float> {
        try #require(frame.instances.first { $0.params.y == KIND_GLYPH }?.uv)
    }

    @Test func pointerScrubsAt120HzWithoutViewRebuilds() throws {
        let rt = Runtime(state: Live<Float>(0), viewport: Vec2(64, 64)) { [ramp] progress, _ in
            el().key("root").size(64, 64)
                .onPointerMoveLocal { (state: inout Live<Float>, event: PointerPress, tx: inout Tx) in
                    state.set(event.local.x / 64)
                    tx.liveOnly()
                }
                .child(icon(ramp, size: 24).key("ic").color(.white).iconProgress(0.75).liveIconProgress(progress))
        }
        rt.checkLiveOnly(false)
        let zero = try uv(rt.renderFrame(at: 0))
        let commits = rt.commitCount
        #expect(!rt.isAnimating)
        #expect(rt.nextWakeDeadline(after: 0) == nil)
        rt.pointerMove(to: Vec2(32, 32), at: 0.001)
        let middle = try uv(rt.renderFrame(at: 1.0 / 120))
        #expect(rt.state.get() == 0.5 && middle != zero)
        #expect(!rt.isAnimating)
        rt.pointerMove(to: Vec2(63, 32), at: 0.010)
        let end = try uv(rt.renderFrame(at: 2.0 / 120))
        #expect(end != middle && rt.state.get() > 0.95)
        #expect(rt.commitCount == commits)
        #expect(rt.liveOnlyEvents >= 2)
        #expect(rt.liveOnlyWarnings.isEmpty)
    }

    @Test func smoothedProgressSamplesInFlightAndSettles() throws {
        let progress = Live<Float>(0)
        let rt = Runtime(state: progress, viewport: Vec2(64, 64)) { [ramp] progress, _ in
            el().sizeFull().child(icon(ramp, size: 24).key("ic").color(.white)
                .liveIconProgress(progress.smooth(Spring(duration: 0.3, bounce: 0))))
        }
        // Coverage is double-buffered. After an even number of flips a
        // new image can occupy the very same atlas origin.
        func centerCoverage(_ origin: SIMD4<Float>) throws -> UInt8 {
            let atlas = rt.textSystem.glyphAtlas
            let bytes = try #require(atlas.pageData(0))
            let index = (Int(origin.y) + 12) * atlas.atlases[0].width + Int(origin.x) + 12
            try #require(bytes.indices.contains(index))
            return bytes[index]
        }
        let first = try uv(rt.renderFrame(at: 0))
        let dark = try centerCoverage(first)
        let node = try #require(rt.flatNodes.first { $0.key == "ic" })
        let key = Runtime<Live<Float>>.LiveKey(path: node.path, target: .iconProgress).id
        let commits = rt.commitCount
        progress.set(3)
        let intermediate = try uv(rt.renderFrame(at: 0.016))
        #expect(rt.isAnimating)
        let value = try #require(rt.liveStore.get(key, Props.ICON_PROGRESS))
        #expect(value > 0 && value < 1)
        #expect(intermediate != first)
        let mid = try centerCoverage(intermediate)
        #expect(mid > dark)
        var settled = intermediate
        for i in 2...120 {
            settled = try uv(rt.renderFrame(at: Double(i) / 60))
            if !rt.isAnimating { break }
        }
        #expect(rt.liveStore.get(key, Props.ICON_PROGRESS) == 1)
        #expect(!rt.isAnimating)
        let bright = try centerCoverage(settled)
        #expect(bright > mid)
        #expect(bright == 255)
        #expect(rt.commitCount == commits)
        progress.snap(-1)
        let reset = try uv(rt.renderFrame(at: 2.1))
        #expect(reset != settled)
        #expect(try centerCoverage(reset) == dark)
        #expect(!rt.isAnimating)
    }
}
