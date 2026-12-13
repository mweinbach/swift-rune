#if !os(WASI)
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Sliding paint commands")
struct SlideStepTests {
    private func shimmer(_ scale: Float, raised: Bool = false, field: Bool = false) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(100, 40), pixelScale: scale) { _, _ in
            let w: Float = 24
            let card: El<Void> = el().key("ink").absolute(x: 0, y: 0).size(40, 12).bg(.white)
            let content: El<Void> = el().key("counter").absolute(x: 0, y: 0).size(w, 12)
                .loopSlide(from: Vec2(1, 0), to: Vec2(-40 / w, 0), easing: .linear)
                .child(field ? card.hit() : card)
            let window: El<Void> = el().key("window").absolute(x: 0, y: 0).size(w, 12)
                .clipFade(left: 6, right: 6)
                .loopSlide(from: Vec2(-1, 0), to: Vec2(40 / w, 0), easing: .linear)
                .child(content)
            let root: El<Void> = el().size(100, 40)
                .child(el().absolute(x: 10, y: 10).size(40, 12).opacity(0.5).child(window))
            return raised ? root.child(el().size(4, 4).raise()) : root
        }
    }

    private func marquee(_ scale: Float, paced: Bool) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(480, 48), pixelScale: scale) { _, _ in
            let spec = LoopSpec.slide(period: 10, from: .zero, to: Vec2(-0.5, 0)).easing(.linear)
            var strip: El<Void> = row().key("strip").size(400, 24).shrink(0).gap(16).centerY()
                .looping(paced ? spec.fps(30) : spec)
            for i in 0..<2 {
                strip = strip.child(el().key("dot-\(i)").size(12, 12).bg(.white))
                strip = strip.child(text("Now Playing — Wayland Bar Marquee").key("text-\(i)")
                    .size(202, 22).shrink(0).color(.white))
            }
            return el().size(480, 48).child(
                el().key("vp").absolute(x: 40, y: 12).size(220, 24)
                    .clipFade(left: 14, right: 14)
                    .child(strip))
        }
    }

    private func stripe(_ scale: Float, frame: Bool, edge: Bool = false) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(300, 60), pixelScale: scale) { _, _ in
            if frame {
                let curve = LoopSpec.slide(period: 2, from: Vec2(-0.5, 0), to: Vec2(1.5, 0)).easing(.linear)
                return el().sizeFull().child(el().absolute(x: 15, y: 12).size(100, 24).bg(.black).clipSoft(0)
                    .child(el().key("strip").absolute(x: 10, y: 4).size(40, 16).bg(.white).looping(curve)))
            }
            let curve = LoopSpec.slide(period: 10, from: .zero, to: Vec2(-0.5, 0)).easing(.linear)
            let strip: El<Void> = row().key("strip").size(200, 24).shrink(0).looping(curve)
                .child(el().key("first").absolute(x: 20, y: 4).size(40, 16).bg(.white))
                .child(el().key("last").absolute(x: edge ? 102.4 : 80, y: 4).size(40, 16).bg(.white))
            return el().sizeFull().child(el().absolute(x: 30, y: 8).size(edge ? 100 : 180, 24)
                .clipFade(left: 10, right: 10).child(strip))
        }
    }

    private func compare(_ fast: Runtime<Void>, _ full: Runtime<Void>, frames: Int, dt: Double, name: String,
                         source: SourceLocation = #_sourceLocation) {
        var now = 0.0
        var frame = fast.renderFrame(at: now)
        _ = full.renderFrame(at: now)
        var hits = 0, movement = 0
        let context = "\(name) at \(fast.pixelScale)×"
        for tick in 1...frames {
            let saved = frame.instances, count = fast.paintCount
            let result = fast.loopStep(frame: &frame, dt: dt)
            #expect(fast.paintCount == count, sourceLocation: source)
            switch result {
            case .success(let patched):
                hits += 1
                if !patched.isEmpty { movement += 1 }
                #expect(patched == Set(patched).sorted(), sourceLocation: source)
                let covered = saved.indices.allSatisfy {
                    saved[$0] == frame.instances[$0] || patched.contains(UInt32($0))
                }
                #expect(covered, "Missed a changed instance in \(context)", sourceLocation: source)
            case .failure:
                let unchanged = saved == frame.instances
                #expect(unchanged, sourceLocation: source)
                #expect(fast.currentTime == now, sourceLocation: source)
                frame = fast.renderFrame(at: now + dt)
            }
            now += dt
            let expected = full.renderFrame(at: now)
            let same = frame.instances.count == expected.instances.count && frame.instances.withUnsafeBytes { a in
                expected.instances.withUnsafeBytes { b in InstanceBytes.same(a, b, 0, expected.instances.count) }
            }
            #expect(same, "Command bytes in \(context), tick \(tick)", sourceLocation: source)
            #expect(frame.marks == expected.marks, sourceLocation: source)
            #expect(fast.activePaintedLoopWake == full.activePaintedLoopWake, sourceLocation: source)
            let elements = fast.elements()
            let matching = elements == full.elements()
            #expect(matching, "Element reports in \(context), tick \(tick)", sourceLocation: source)
            let geometry = elements.allSatisfy {
                let l = fast.hitGeometryByPath[$0.path], r = full.hitGeometryByPath[$0.path]
                return l?.rect == r?.rect && l?.clipRect == r?.clipRect && l?.parentScreenClip == r?.parentScreenClip
            }
            #expect(geometry, "Hit geometry in \(context), tick \(tick)", sourceLocation: source)
            if !same || !matching || !geometry { break }
        }
        #expect(hits >= 10, "Too few successful steps in \(context)", sourceLocation: source)
        #expect(movement >= 2, "No visible progression in \(context)", sourceLocation: source)
    }

    @Test func movingClipsAndStripsMatchOrdinaryPaint() {
        for scale: Float in [1, 1.25, 1.5, 1.6, 1.75, 1.8, 2] {
            for raised in [false, true] {
                compare(shimmer(scale, raised: raised), shimmer(scale, raised: raised), frames: 42,
                        dt: 1.0 / 60, name: raised ? "raised" : "shimmer")
            }
            for paced in [false, true] {
                compare(marquee(scale, paced: paced), marquee(scale, paced: paced), frames: 60,
                        dt: paced ? 1.0 / 30 : 1.0 / 60, name: paced ? "paced" : "labels")
            }
            compare(stripe(scale, frame: true), stripe(scale, frame: true), frames: 90, dt: 1.0 / 60, name: "framed")
            compare(stripe(scale, frame: false, edge: true), stripe(scale, frame: false, edge: true),
                    frames: 60, dt: 0.01, name: "edge")
        }
    }

    @Test func refusesInteractiveTransformedAndDecoratedTreesWithoutAdvancing() {
        enum Block: CaseIterable {
            case vertical, backdrop, ancestorTurn, ancestorScale, rounded, hit, nestedLoop, nestedClip, unclipped
            case anchor, boundary, scaled, underline, background, strike, ime, drag, pixels
            case truncate, slanted, cache, live, noSnap, stencil
        }
        for block in Block.allCases {
            let rt = Runtime<Void>(state: (), viewport: Vec2(300, 100)) { _, _ in
                let target = block == .vertical ? Vec2(0, -0.5) : Vec2(-0.5, 0)
                let spec = LoopSpec.slide(period: 4, from: .zero, to: target).easing(.linear)
                var child: El<Void> = el().key("target").absolute(x: 20, y: 4).size(40, 16).bg(.white)
                switch block {
                case .backdrop: child = child.backdropBlur(4)
                case .hit: child = child.hit()
                case .nestedLoop: child = child.looping(.rotation(period: 1))
                case .nestedClip: child = child.clipSoft(0)
                case .scaled: child = child.scale(1.5)
                case .underline: child = text("Hello world").spans([RichSpan(0..<5).underline()])
                case .background: child = text("Hello world").spans([RichSpan(0..<5).bg(.black)])
                case .strike: child = text("Hello world").strikes([(0..<5, nil)])
                case .ime: child = child.imeCursor()
                case .drag: child = child.windowDrag()
                case .pixels: child = child.pixels(Pixels())
                case .truncate: child = text("Hello world").truncate()
                case .slanted: child = child.slant(0.25)
                case .cache: child = child.cache()
                case .live: child = child.liveOpacity(Live<Float>(0.8).binding)
                case .noSnap: child = child.pixelSnap(false)
                case .stencil: child = child.paintContainedSelf()
                default: break
                }
                var viewport: El<Void> = el().absolute(x: 30, y: 24).size(180, 24)
                if block == .rounded {
                    viewport = viewport.clipSoft(0).clipRounded(8)
                } else if block != .unclipped {
                    viewport = viewport.clipFade(left: 8, right: 8)
                }
                var wrap = el().size(300, 100).child(viewport.child(el().size(200, 24).looping(spec).child(child)))
                if block == .ancestorScale { wrap = wrap.scale(1.5) }
                if block == .ancestorTurn { wrap = wrap.rotate(0.2) }
                var root = el().key("outer").size(300, 100).child(wrap)
                let tip: El<Void> = el().key("tip").size(20, 10).bg(.white)
                if block == .anchor {
                    root = root.child(tip.anchored("target", side: .top, align: .center, gap: 4))
                } else if block == .boundary {
                    root = root.child(tip.anchored("outer", side: .top, align: .center, gap: 4).anchoredIn("target"))
                }
                return root
            }
            var frame = rt.renderFrame(at: 0)
            let initial = rt.elements(), before = frame.instances
            let result = rt.loopStep(frame: &frame, dt: 0.1)
            guard case let .failure(reason) = result else {
                Issue.record("Accepted an ineligible slide with \(block)")
                continue
            }
            let expected: String?
            switch block {
            case .anchor, .boundary: expected = "a marquee holds an anchor"
            case .scaled: expected = "a marquee over nested transforms"
            case .underline, .background, .strike, .truncate: expected = "a marquee over dynamic or clipped text"
            case .ime, .drag, .hit: expected = "a marquee over input"
            case .pixels, .slanted, .noSnap, .stencil: expected = "a marquee over unsupported layer or surface"
            default: expected = nil
            }
            if let expected { #expect(reason.reason == expected, "Blocked by \(block)") }
            #expect(rt.currentTime == 0)
            #expect(frame.instances == before)
            #expect(rt.elements() == initial)
            _ = rt.renderFrame(at: 0.1)
            if block == .anchor {
                let oldX = initial.first { $0.key == "tip" }?.rect.first
                let newX = rt.elements().first { $0.key == "tip" }?.rect.first
                #expect((newX ?? 0) < (oldX ?? 0))
            }
        }
        let rt = shimmer(1, field: true)
        var frame = rt.renderFrame(at: 0)
        #expect(rt.loopStep(frame: &frame, dt: 0.1) == .failure(LoopStepRefusal("a slide over input")))
    }

    @Test func staticTickMovesNoInstancesAndWrapRestoresOriginalCommands() throws {
        let rt = stripe(1, frame: false)
        var frame = rt.renderFrame(at: 0)
        let original = frame.instances
        let patched = try rt.loopStep(frame: &frame, dt: 0.01).get()
        #expect(patched.isEmpty)
        for _ in 1...20 { _ = try rt.loopStep(frame: &frame, dt: 0.01).get() }
        #expect(frame.instances[0].rect.x == original[0].rect.x - 2)
        let restored = rt.renderFrame(at: 10)
        #expect(restored.instances == original)
    }

    @Test func enteringDwellNeedsOrdinaryPaintAndArmsQuietWake() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 40)) { _, _ in
            let shelf = Easing.piecewise([Vec2(0, 0), Vec2(0.4, 0.5), Vec2(0.6, 0.5), Vec2(1, 1)])
            let spec = LoopSpec.slide(period: 5, from: .zero, to: Vec2(-0.5, 0)).easing(shelf)
            return el().sizeFull().child(el().absolute(x: 30, y: 8).size(180, 24).clipFade(left: 8, right: 8)
                .child(el().size(200, 24).looping(spec)
                    .child(el().absolute(x: 40, y: 4).size(40, 16).bg(.white))))
        }
        _ = rt.renderFrame(at: 0)
        var frame = rt.renderFrame(at: 1.98)
        #expect(rt.loopStep(frame: &frame, dt: 0.05) == .failure(LoopStepRefusal("a slide dwelling")))
        #expect(rt.currentTime == 1.98)
        _ = rt.renderFrame(at: 2.03)
        #expect(abs((rt.nextWakeDeadline(after: 2.03) ?? 0) - 3) < 1e-5)
    }
}
#endif
