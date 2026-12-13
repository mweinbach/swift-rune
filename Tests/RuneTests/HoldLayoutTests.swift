import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Exiting flex slots")
struct HoldLayoutTests {
    private func stack(hold: Bool = true, delay: Float = 0, parentTransition: Bool = false)
        -> Runtime<[String]> {
        Runtime(state: ["a", "b", "c"], viewport: Vec2(200, 200), pixelScale: 1) { keys, _ in
            let transition: Transition = hold ? .opacity.holdLayout() : .opacity
            var container: El<[String]> = col().wFull()
            if parentTransition { container = container.childExit(transition) }
            for key in keys {
                var item: El<[String]> = el().key(key).wFull().h(44).bg(.white).exitDelay(delay)
                if !parentTransition { item = item.transition(transition) }
                container = container.child(item)
            }
            return container
        }
    }

    @Test(arguments: [false, true])
    func verticalCollapseTracksFollowingSiblingWithoutRelayout(_ native: Bool) throws {
        for hold in [false, true] {
            for parent in [false, true] {
                let rt = stack(hold: hold, parentTransition: parent)
                func frame(_ time: Double) {
                    if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
                }
                frame(0)
                rt.update { rows, _ in rows.remove(at: 1) }
                frame(0.01)
                let baseline = rt.stats
                var heights: [Float] = []
                for f in 1...80 {
                    frame(0.01 + Double(f) / 120)
                    guard let b = rt.presented("b")?.rect else { break }
                    let c = try #require(rt.presented("c")?.rect)
                    heights.append(b[3])
                    if hold {
                        #expect(abs(b[1] + b[3] - c[1]) < 0.5)
                        #expect(b[1] + b[3] <= c[1] + 0.05)
                    } else {
                        #expect(abs(b[3] - 44) < 0.01)
                    }
                }
                #expect(heights.count >= 8)
                #expect(heights.contains(where: { $0 < 20 }) == hold)
                frame(2)
                #expect(rt.stats.rebuilds == baseline.rebuilds)
                #expect(rt.stats.commits == baseline.commits)
                #expect(rt.presented("b") == nil)
                #expect(rt.exitPaintSlots.isEmpty)
            }
        }
    }

    @Test(arguments: [false, true], [false, true])
    func horizontalGrowthRTLAndGapKeepEdgesSeparate(_ rtl: Bool, _ growing: Bool) throws {
        let rt = Runtime(state: ["a", "b", "c", "d"], viewport: Vec2(400, 80), pixelScale: 1) { keys, _ in
            var root: El<[String]> = row().w(360).h(40).gap(8).justifyCenter()
            if rtl { root = root.dir(.rtl) }
            for key in keys {
                let child: El<[String]> = el().key(key).h(32).bg(.white).transition(.opacity.holdLayout())
                root = root.child(growing ? child.grow(1) : child.w(80))
            }
            return root
        }
        _ = rt.frame(at: 0)
        let original = try #require(rt.presented("b")?.rect)
        rt.update { keys, _ in keys = ["a", "d"] }
        var collapsed = false
        for i in 1...25 {
            _ = rt.frame(at: Double(i) / 60)
            let rows = ["a", "b", "c", "d"].compactMap { rt.presented($0)?.rect }
            if rows.count < 4 { break }
            if rows[1][2] < original[2] * 0.5 { collapsed = true }
            let visual = rows.sorted { $0[0] < $1[0] }
            for (left, right) in zip(visual, visual.dropFirst()) {
                #expect(left[0] + left[2] <= right[0] + 0.1)
            }
        }
        #expect(collapsed)
    }

    @Test func sequentialRemovalAndInterruptedRevival() throws {
        let rt = stack()
        _ = rt.frame(at: 0)
        rt.update { keys, _ in keys = ["a", "c"] }
        for i in 1...5 { _ = rt.frame(at: Double(i) / 60) }
        let before = try #require(rt.presented("b"))
        #expect(before.rect[3] > 2 && before.rect[3] < 42)
        #expect(before.opacity > 0.1 && before.opacity < 0.95)
        rt.update { keys, _ in keys = ["a", "b", "c"] }
        _ = rt.frame(at: 0.10)
        let after = try #require(rt.presented("b"))
        #expect(after.rect[3] > 2 && after.rect[3] < 42)
        _ = rt.frame(at: 1.5)
        let settled = try #require(rt.presented("b"))
        #expect(abs(settled.rect[3] - 44) < 0.1)
        #expect(abs(settled.opacity - 1) < 0.01)
        rt.update { keys, _ in keys = ["a", "c"] }
        _ = rt.frame(at: 1.51)
        _ = rt.frame(at: 1.56)
        rt.update { keys, _ in keys = ["c"] }
        for i in 1...9 {
            _ = rt.frame(at: 1.56 + Double(i) / 120)
            let c = try #require(rt.presented("c")?.rect)
            for name in ["a", "b"] {
                if let item = rt.presented(name)?.rect { #expect(item[1] + item[3] <= c[1] + 0.1) }
            }
        }
    }

    @Test func ineligibleContainersAndDelayedExitsPreserveTheirSize() throws {
        for mode in 0..<4 {
            let rt = Runtime(state: true, viewport: Vec2(220, 200), pixelScale: 1) { visible, _ in
                var root: El<Bool> = col().wFull().flexWrap(mode == 0)
                if visible {
                    var item: El<Bool> = el().key("item").size(80, 40).bg(.white)
                        .transition(.opacity.holdLayout()).exitDelay(mode == 1 ? 0.1 : 0)
                    if mode == 2 { item = item.absolute(x: 20, y: 20) }
                    root = root.child(item)
                }
                return root
            }
            rt.reducedMotion = mode == 3
            _ = rt.frame(at: 0)
            rt.update { visible, _ in visible = false }
            _ = rt.frame(at: 0.01)
            _ = rt.frame(at: 0.09)
            if mode != 3 { #expect(rt.presented("item") != nil) }
            if let size = rt.presented("item")?.rect {
                #expect(abs(size[2] - 80) < 0.01)
                #expect(abs(size[3] - 40) < 0.01)
            }
        }
    }

    @Test(arguments: [false, true], [false, true])
    func ownGlyphsAndDescendantsClipToMovingBounds(_ leaf: Bool, _ native: Bool) throws {
        let rt = Runtime(state: ["a", "b", "c"], viewport: Vec2(200, 200), pixelScale: 1) { keys, _ in
            var root: El<[String]> = col().w(200)
            for key in keys {
                let color = key == "b" ? Color(r: 1, g: 0, b: 0, a: 1) : .white
                let content: El<[String]> = leaf
                    ? text("Example").color(color)
                    : col().child(el().key("\(key)-child").w(200).h(44).bg(color))
                root = root.child(content.key(key).size(200, 44).transition(.opacity.holdLayout()))
            }
            return root
        }
        func clips(_ time: Double) -> [SIMD4<Float>] {
            if native {
                return rt.renderFrame(at: time).instances.filter {
                    $0.params.y == (leaf ? KIND_GLYPH : KIND_RECT) && $0.fill.x > $0.fill.z + 0.1
                }.map(\.clip)
            }
            return rt.frame(at: time).primitives.filter {
                $0.kind == (leaf ? .glyph : .roundedRect) && $0.fill.x > $0.fill.z + 0.1
            }.map(\.clip)
        }
        _ = clips(0)
        rt.update { keys, _ in keys = ["a", "c"] }
        _ = clips(0.01)
        let painted = clips(0.08)
        let b = try #require(rt.presented("b")?.rect)
        #expect(b[3] < 40)
        #expect(!painted.isEmpty)
        // Device clips are LTRB for native frames, XYWH in RuneRef.
        #expect(painted.allSatisfy { clip in
            let bottom = native ? clip.w : clip.y + clip.w
            return clip.y >= b[1] - 1 && bottom <= b[1] + b[3] + 1
        })
    }

    @Test func indexedNeighborSearchAgreesWithLinearScan() {
        var rng: UInt64 = 0xC12ABE91
        func next() -> Float {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int((rng >> 42) % 61) - 30)
        }
        for trial in 0..<30 {
            var siblings: [SurvivingSibling] = []
            for i in 0..<100 {
                let start: Float = i < 5 ? (i % 2 == 0 ? 0 : -0.0) : next()
                let end = i < 5 ? Float(0) : start + abs(next())
                siblings.append(.init(oldIndex: i, newIndex: 100 - i, oldStart: start, oldEnd: end,
                                      newStart: next(), newEnd: next()))
            }
            if trial % 2 == 0 { siblings.reverse() }
            let index = SiblingIndex(siblings)
            for offset in 0..<120 {
                let start = next()
                let mid = offset % 3 == 0 ? Float(0.0001) : start + 0.5 * abs(next())
                let reverse = offset % 2 == 0
                let exiting = offset % 5 == 0
                let pair = index.neighbors(offset, start: start, mid: mid, exiting: exiting, reverse: reverse)
                let scan = SiblingIndex.scan(siblings, previous: offset, start: start, mid: mid,
                                             exiting: exiting, reverse: reverse)
                if pair.lower != scan.0 || pair.upper != scan.1 {
                    Issue.record("Neighbor mismatch at trial \(trial), query \(offset)")
                    return
                }
            }
        }
    }
}
