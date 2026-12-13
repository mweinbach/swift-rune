import Testing
@testable import Rune

@Suite("Active and passive shape builders", .serialized)
struct LiveShapeRuntimeTests {
    @Test func publicationInvalidatesPaintOnly() {
        let initial = Shape().rect([0, 0, 20, 20], color: .black)
        let live = LiveShape(initial)
        let runtime = Runtime(state: true, viewport: Vec2(80, 40), pixelScale: 1, systemDark: false) { visible, _ in
            if visible { return canvasLive(live).size(40, 40).key("canvas") }
            return el().size(40, 40)
        }
        let first = runtime.frame(at: 0)
        let count = runtime.stats.commits
        #expect(!runtime.livePending)
        #expect(!live.set(initial))
        #expect(!runtime.livePending)
        #expect(live.set(Shape().rect([10, 10, 15, 15], color: .white)))
        #expect(runtime.livePending)
        let second = runtime.frame(at: 0.01)
        #expect(first != second)
        #expect(runtime.stats.commits == count)
        #expect(!runtime.livePending)
        runtime.update(at: 0.02) { state, _ in state = false }
        _ = runtime.frame(at: 0.02)
        _ = runtime.frame(at: 1)
        live.set(initial)
        #expect(!runtime.livePending)
    }

    @Test func revisionCacheUsesSizeAndScale() {
        let revision = LiveRev()
        var builds = 0
        let runtime = Runtime(state: (), viewport: Vec2(60, 60), pixelScale: 1, systemDark: false) { _, _ in
            canvasWithLive(revision) { size, scale, spare in
                builds += 1
                #expect(spare.isEmpty)
                return spare.rect([0, 0, size.x, size.y], color: builds.isMultiple(of: 2) ? .black : .white)
            }.size(50, 50)
        }
        let first = runtime.frame(at: 0)
        let commits = runtime.stats.commits
        _ = runtime.frame(at: 0.1)
        #expect(builds == 1)
        revision.bump()
        #expect(runtime.livePending)
        let newer = runtime.frame(at: 0.2)
        #expect(newer != first && builds == 2)
        #expect(runtime.stats.commits == commits)
        var number: UInt64 = 1
        var passiveCalls = 0
        let passive: El<Void> = el().shapeWithRev({ number }) { _, _, buffer in passiveCalls += 1; return buffer }
        let size = Vec2(10, 10)
        let builder = passive._cold?.shapeBuilder
        _ = builder?(size, 1)
        _ = builder?(size, 1)
        _ = builder?(size, 2)
        _ = builder?(Vec2(12, 10), 2)
        number += 1
        _ = builder?(Vec2(12, 10), 2)
        #expect(passiveCalls == 4 && builder?.source == nil)
    }
}
