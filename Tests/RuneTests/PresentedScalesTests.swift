// crates/rune/src/runtime/paint/state_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Lazy scale and growth paint state")
struct PresentedScalesTests {
    @Test func visitsDoNotAllocateTransformsAndCopiesKeepTheirOwnHistory() {
        let count = 137
        let ids = (0..<count).map { NodeId(UInt64($0 + 1)) }
        let paths = (0..<count).map { "key-\($0)" }
        var frame = PresentedScales(count: count,
                                    byPath: Dictionary(uniqueKeysWithValues: zip(paths, 0..<count)),
                                    byId: Dictionary(uniqueKeysWithValues: zip(ids, 0..<count)),
                                    hasExits: false)
        let normal = Vec2(1, 1)
        for i in 0..<count where i != 64 {
            frame.record(at: i, path: paths[i], id: ids[i], scale: normal, motion: .still)
        }
        #expect(frame.sampleCapacity == 0)
        #expect(frame.retainedBytes < count)
        for i in 0..<count {
            #expect(frame[paths[i]] == (i == 64 ? nil : normal))
            #expect(frame.motion(for: ids[i]) == (i == 64 ? nil : PaintScaleMotion.still))
        }
        let previous = frame
        frame.record(at: 64, path: paths[64], id: ids[64], scale: normal, motion: .moving)
        #expect(frame.sampleCapacity == 0)
        #expect(frame.retainedBytes < count)
        #expect(frame.motion(for: ids[64]) == .moving)
        #expect(frame.motion(for: ids[63]) == .still)
        #expect(previous.sampleCapacity == 0 && previous[paths[64]] == nil)

        frame.record(at: 127, path: paths[127], id: ids[127], scale: Vec2(0.5, 0.25), motion: .live)
        #expect(frame.sampleCapacity >= count)
        #expect(frame[paths[127]] == Vec2(0.5, 0.25))
        #expect(frame.motion(for: ids[127]) == .live)
        #expect(frame.motion(for: ids[64]) == .moving)
        frame.record(at: 64, path: paths[64], id: ids[64], scale: normal, motion: .live)
        #expect(frame.motion(for: ids[64]) == .live)
        frame.record(at: 64, path: paths[64], id: ids[64], scale: normal, motion: .still)
        #expect(frame.motion(for: ids[64]) == .still)
        #expect(frame[paths[128]] == normal && previous[paths[127]] == normal)
        frame.record(at: 127, path: paths[127], id: ids[127], scale: normal, motion: .still)
        #expect(frame[paths[127]] == normal && frame.motion(for: ids[127]) == .still)
    }

    @Test(arguments: [true, false])
    func scaleAllocationFollowsTheCurrentFrame(_ native: Bool) throws {
        let rt = Runtime(state: 0, viewport: Vec2(360, 390)) { version, _ in
            var list: El<Int> = col().key("list").size(180, 280)
            if version == 2 { list = list.growth() }
            for i in 0..<70 {
                list = list.child(el().key("row-\(i)").size(100, 4).bg(.black))
            }
            return col().sizeFull().key("root").child(list)
                .child(el().key("card").size(80, 40).bg(.white).scale(version == 1 ? 0.5 : 1))
        }
        func paint(_ version: Int) {
            let time = Double(version) / 60
            if version > 0 { rt.update(at: time) { $0 = version; $1.instant() } }
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        paint(0)
        let count = rt.flatNodes.count
        let root = try #require(rt.flatNodes.first { $0.key == "root" })
        let card = try #require(rt.flatNodes.first { $0.key == "card" })
        #expect(count > 64)
        #expect(rt.growthRows.isEmpty && rt.growthStacks.isEmpty)
        #expect(rt.presentedScales.sampleCapacity == 0)
        #expect(rt.presentedScales.retainedBytes < count)
        #expect(rt.presentedScales[card.path] == Vec2(1, 1))
        if native {
            _ = try rt.paintSubtreeAtScale("card", scale: 2).get()
            #expect(rt.presentedScales.sampleCapacity == 0)
            #expect(rt.presentedScales[card.path] == Vec2(1, 1))
        }

        paint(1)
        #expect(rt.presentedScales.sampleCapacity >= count)
        #expect(rt.presentedScales[card.path] == Vec2(0.5, 0.5))
        #expect(rt.presentedScales[root.path] == Vec2(1, 1))
        #expect(rt.growthRows.isEmpty && rt.growthStacks.isEmpty)

        paint(2)
        #expect(rt.presentedScales.sampleCapacity == 0)
        #expect(rt.presentedScales[card.path] == Vec2(1, 1))
        #expect(!rt.growthRows.isEmpty || !rt.growthStacks.isEmpty)
    }
}
