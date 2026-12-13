#if !os(WASI)
import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Quiet loop slots and clamped input")
struct QuietLoopPaintTests {
    enum Motion: Sendable, CaseIterable { case cycle, icon, shimmer, marquee, dots }

    private static let pulse = SVGIcon(viewBox: 16, body: """
        <circle cx="8" cy="8" r="4" fill="currentColor">
          <animate attributeName="opacity" values="0.2;1;0.2" dur="1s" repeatCount="indefinite"/>
        </circle>
        """)

    private static func moving(_ motion: Motion) -> El<Void> {
        let cycle = Cycle(period: 1, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], fps: Cycle.DISPLAY_RATE)
        switch motion {
        case .cycle: return el().key("dot").size(16, 16).bg(.white).a11yHidden().cycle(cycle)
        case .icon: return icon(pulse, size: 16).key("icon").size(20, 20).color(.white)
        case .shimmer:
            let counter: El<Void> = el().key("counter").absolute(x: 0, y: 0).size(40, 16)
                .loopSlide(from: Vec2(1, 0), to: Vec2(-3, 0), easing: .linear)
                .child(el().key("ink").absolute(x: 0, y: 0).size(120, 16).bg(.white))
            return el().size(120, 16).child(el().key("window").absolute(x: 0, y: 0).size(40, 16)
                .clipFade(left: 6, right: 6)
                .loopSlide(from: Vec2(-1, 0), to: Vec2(3, 0), easing: .linear).child(counter))
        case .marquee:
            let spec = LoopSpec.slide(period: 1, from: .zero, to: Vec2(-0.5, 0)).easing(.linear)
            return el().size(120, 20).clipFade(left: 5, right: 5).child(el().key("strip")
                .size(200, 20).shrink(0).looping(spec).child(el().key("item").size(60, 20).bg(.white)))
        case .dots:
            return el().size(16, 16).pixelSnap(false).dotCycle(DotCycle(view: 16, color: .white, fps: 30,
                dots: [DotCycleDot(x: 2, y: 3, size: 2, radius: 0.5, still: 0.4, cycle: cycle)]))
        }
    }

    private func fixture(_ motion: Motion) -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(240, 300), pixelScale: 1) { _, _ in
            var list: El<Void> = col().key("list").size(240, 180).scrollY(stickBottom: false)
            for i in 0..<60 {
                list = list.child(el().key("row-\(i)").size(220, 10).shrink(0).bg(.white))
            }
            var header: El<Void> = row().size(240, 16)
            for i in 0..<96 { header = header.child(el().size(2, 16).key("hdr-\(i)").bg(.white)) }
            return col().key("root").sizeFull().child(header).child(Self.moving(motion)).child(list)
        }
        rt.setSystemReducedMotion(false)
        rt.setWheelGlide(false)
        return rt
    }

    @Test(arguments: Motion.allCases)
    func clampedWheelMatchesFreshPaint(_ motion: Motion) throws {
        let fast = fixture(motion), full = fixture(motion)
        var frame = fast.renderFrame(at: 0)
        _ = full.renderFrame(at: 0)
        let paint = fast.paintCount
        let commit = fast.viewCommitCount
        for i in 1...12 {
            let prior = frame.instanceStream?.generation
            let time = Double(i) / 120
            for rt in [fast, full] {
                rt.wheel(WheelEvent(dy: 20_000, notch: true), at: Vec2(120, 150), now: rt.currentTime)
            }
            full.idlePaint.invalidate()
            frame = fast.renderFrame(at: time)
            let expected = full.renderFrame(at: time)
            #expect(frame.instances.count == expected.instances.count)
            if frame.instances.count == expected.instances.count {
                let match = frame.instances.withUnsafeBytes { a in
                    expected.instances.withUnsafeBytes { b in InstanceBytes.same(a, b, 0, frame.instances.count) }
                }
                #expect(match)
            }
            #expect(fast.isAnimating == full.isAnimating)
            #expect(fast.animSources == full.animSources)
            #expect(fast.paintCount == paint)
            #expect(fast.viewCommitCount == commit)
            if motion == .cycle {
                let proof = try #require(frame.uploadPrefixProof)
                #expect(proof.baseStreamGen == prior)
                #expect(proof.nextStreamGen != prior)
                #expect(fast.animSources == AnimSource.loop)
                #expect(fast.quietLoopPatches == UInt64(i))
            }
        }
        #expect(fast.idleBuildSkips == 12)
        #expect(fast.quietLoopPatches > 0)
        if motion == .dots { #expect(fast.quietLoopPatches == 3) }
        fast.wheel(WheelEvent(dy: -24, notch: true), at: Vec2(120, 150), now: fast.currentTime)
        _ = fast.renderFrame(at: 0.11)
        #expect(fast.paintCount > paint)
    }

    @Test func freshPushSurfaceDoesNotInvalidateThePaintStream() throws {
        let surface = NativeSurface()
        let revision = LiveRev()
        let rt = Runtime(state: (), viewport: Vec2(256, 64), pixelScale: 1) { _, _ in
            var root: El<Void> = row().sizeFull()
            for i in 0..<80 { root = root.child(el().key("r-\(i)").size(2, 12).bg(.white)) }
            let canvas: El<Void> = canvasWithLive(revision) { _, _, shape in
                shape.rect([0, 0, 10, Float(10 + revision.get())], color: .white)
            }
            return root.child(canvas.key("canvas").size(16, 16))
                .child(nativeSurface(surface, .stretch).size(32, 32))
        }
        func push(_ v: UInt8) throws {
            let bytes = try ByteFrame(width: 1, height: 1, format: .rgba, color: .srgb, planes: [Data([v, 0, 0, 255])])
            try surface.pushBytes(bytes, frameId: UInt64(v))
        }
        try push(1)
        let first = rt.renderFrame(at: 0)
        let paint = rt.paintCount
        try push(2)
        let next = rt.renderFrame(at: 0.01)
        #expect(rt.paintCount == paint)
        #expect(rt.idleBuildSkips == 1)
        #expect(first.instances == next.instances)
        #expect(next.surfaces.count == 1)
        revision.bump()
        let spliced = rt.renderFrame(at: 0.015)
        #expect(rt.activeShapeSplices == 1)
        #expect(spliced.surfaces.count == 1)
        #expect(spliced.instances != first.instances)
        rt.idlePaint.invalidate()
        let rebuilt = rt.renderFrame(at: 0.02)
        #expect((rebuilt.uploadPrefixProof?.prefixLen ?? 0) >= 80)

        let cycling = Runtime(state: (), viewport: Vec2(100, 40), pixelScale: 1) { _, _ in
            row().sizeFull().child(Self.moving(.cycle)).child(nativeSurface(surface, .stretch).size(32, 32))
        }
        cycling.setSystemReducedMotion(false)
        var frame = cycling.renderFrame(at: 0)
        try push(3)
        let changes = try cycling.loopStep(frame: &frame, dt: 1 / 60).get()
        #expect(!changes.isEmpty)
        #expect(frame.surfaces.count == 1)
    }
}
#endif
