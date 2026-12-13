import Testing
import RuneMotion
@testable import Rune

/// Matches the first-frame and retry cases of runtime/commit/settle_unpinned_tests.rs.
@Suite("Fresh virtual rows cover the viewport before filling offscreen rows")
struct FreshVirtualWindowTests {
    private final class Counts {
        var views = 0
        var passes = 0
        var built: [Int] = []
    }

    private func make(_ counts: Counts, open: Bool, estimate: Float, height: Float) -> Runtime<Bool> {
        Runtime(state: open, viewport: Vec2(300, height), pixelScale: 1) { shown, _ in
            counts.views += 1
            guard shown else { return col().key("closed").size(300, height) }
            let list: El<Bool> = col().key("rows").wFull().growth()
                .virtualRows(count: 500, estimatedRowHeight: estimate, key: { _, i in "r\(i)" }) { _, i in
                    if i == 0 { counts.passes += 1 }
                    counts.built.append(i)
                    return el().wFull().h(20).bg(.white)
                }
            return col().key("scroll").size(300, height).scrollY(stickBottom: false).child(list)
        }
    }

    @Test(arguments: [Float(20), 60])
    func instantOpenFillsThroughRemounts(estimate: Float) throws {
        let counts = Counts()
        let rt = make(counts, open: false, estimate: estimate, height: 300)
        _ = rt.frame(at: 0)
        rt.update(at: 1.0 / 120) { open, tx in open = true; tx.instant() }
        _ = rt.frame(at: 1.0 / 120)
        let first = try #require(rt.virtualLists.values.first)
        let prefix = first.computeOffsets(estimated: estimate).0
        #expect(!first.leavesVisibleGap(offset: 0, viewport: 300, prefix: prefix, pinned: false))
        #expect(first.deferredOverscan && first.wantsMoreFrames)
        #expect(rt.isAnimating)
        if estimate == 20 {
            #expect(first.lastMountedRange == 0..<16)
        } else {
            #expect(first.lastMountedRange.lowerBound == 0)
            #expect((15...20).contains(first.lastMountedRange.count))
        }
        let views = counts.views
        for frame in 2...65 { _ = rt.frame(at: Double(frame) / 120) }
        #expect(counts.views == views)
        #expect(rt.virtualLists.values.first?.lastMountedRange == 0..<45)
        #expect(rt.virtualLists.values.first?.deferredOverscan == false)
    }

    @Test func twentyfoldOverestimateDoesNotForceAllRows() throws {
        let counts = Counts()
        let rt = make(counts, open: true, estimate: 400, height: 600)
        _ = rt.frame(at: 0)
        let first = try #require(rt.virtualLists.values.first)
        let prefix = first.computeOffsets(estimated: 400).0
        #expect(!first.leavesVisibleGap(offset: 0, viewport: 600, prefix: prefix, pinned: false))
        #expect(counts.passes <= 4)
        #expect(counts.built.count < 60)
        #expect((30..<60).contains(first.lastMountedRange.count))
    }

    @Test func knownAndMeasuredRowsDoNotTriggerSizingWorkForOffscreenGaps() {
        var list = RuntimeVirtualListState()
        list.lastKeys = (0..<100).map(String.init)
        list.deferredOverscan = true
        let prefix = (0...100).map { Float($0 * 20) }
        func window() -> Range<Int> {
            list.overscanWindow(offset: 0, viewport: 100, prefix: prefix, count: 100, indexed: true,
                                pinnedIndices: [], spreadPinned: true, estimated: 80).mounted
        }
        #expect(window() == 0..<6)
        for row in 0..<5 { list.measuredByKey[String(row)] = 20 }
        #expect(window() == 0..<6)
        // A surviving visible key identifies a committed list. Its measured
        // window must not collapse back to the first-frame guard.
        list.lastMountedSnapshot = .init(mountedKeys: ["4"], range: 4..<5, topSpacerH: 80,
                                         botSpacerH: 1900, padTop: 0, padBottom: 0)
        #expect(window() == 0..<15)
    }
}
