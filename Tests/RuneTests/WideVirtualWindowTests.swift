import Testing
@testable import Rune

@Suite("Large virtual documents")
struct WideVirtualWindowTests {
    private static let base: Double = 320_000_000

    private static func height(_ row: Int) -> Float {
        row < 10_000 ? 32_000 : row < 10_020 ? 1 : 32
    }

    private func settle<S>(_ runtime: Runtime<S>, at time: Double) {
        for frame in 0..<24 {
            _ = runtime.frame(at: time + Double(frame) / 60)
            if !runtime.hasPendingCommit && !runtime.isAnimating { return }
        }
    }

    private func document(_ report: @escaping (ScrollPos) -> Void = { _ in }) -> Runtime<[Int]> {
        Runtime<[Int]>(state: [], viewport: Vec2(240, 120)) { _, _ in
            let rows: El<[Int]> = col().key("rows").wFull().growth().instantChanges()
                .virtualOverscan(0).virtualRowsVersion(1)
                .virtualRows(count: 10_040, estimatedRowHeight: 32, key: { _, row in "r\(row)" }) { _, row in
                    El<[Int]>().wFull().h(Self.height(row)).bg(.white).onPress { $0.append(row) }
                }
                .virtualRowHeights { _, row in Self.height(row) }
                .virtualRowHeightsVersion(1)
            return col().key("scroll").size(240, 120).scrollY(stickBottom: false)
                .onScrollOffset(report).child(rows)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func centeredRevealPreservesTheHalfPointOfAOnePointRow(animated: Bool, commit: Bool) throws {
        let rt = document()
        settle(rt, at: 0)
        rt.updateIf(at: 1) { _, tx in
            if animated { tx.scrollCenterIn("scroll", "r10005") }
            else { tx.scrollCenterInInstant("scroll", "r10005") }
            return commit
        }
        var frames = 0
        for step in 0..<300 {
            frames += 1
            _ = rt.frame(at: 1 + Double(step) / 60)
            if !rt.hasPendingCommit && !rt.isAnimating { break }
        }
        #expect(frames < 300)
        #expect(rt.scrollOffset64(forKey: "scroll").y == Self.base + 5.5 - 60)
        let target = try #require(rt.element(byKey: "r10005"))
        #expect(abs(target.rect[1] - 59.5) < 0.01)

        // Adjacent rows share the same Float coordinate at this distance.
        rt.update { _, tx in tx.scrollCenterInInstant("scroll", "r10006") }
        _ = rt.frame(at: 7)
        #expect(rt.scrollOffset64(forKey: "scroll").y == Self.base + 6.5 - 60)
        let neighbor = try #require(rt.element(byKey: "r10006"))
        #expect(abs(neighbor.rect[1] - 59.5) < 0.01)
    }

    @Test func centeredRevealPreservesPrecisionWhenCheckingAClippedRow() throws {
        let rt = document()
        settle(rt, at: 0)
        rt.update(at: 1) { _, tx in tx.scrollToYF64("scroll", Self.base + 0.75) }
        settle(rt, at: 1)
        let partial = try #require(rt.element(byKey: "r10000"))
        #expect(partial.rect[1] == -0.75)
        rt.updateIf(at: 2) { _, tx in
            tx.scrollCenterUnlessVisibleInInstant("scroll", "r10001")
            return false
        }
        settle(rt, at: 2)
        #expect(rt.scrollOffset64(forKey: "scroll").y == Self.base + 0.75)
        rt.updateIf(at: 3) { _, tx in
            tx.scrollCenterUnlessVisibleInInstant("scroll", "r10000")
            return false
        }
        settle(rt, at: 3)
        #expect(rt.scrollOffset64(forKey: "scroll").y == Self.base - 59.5)
        let centered = try #require(rt.element(byKey: "r10000"))
        #expect(abs(centered.rect[1] - 59.5) < 0.01)
    }

    @Test func keyboardPagesPreserveFractionalPositionsInRebasedRows() {
        let rt = document()
        settle(rt, at: 0)
        let start = Self.base + 1.25
        rt.update { _, tx in tx.scrollToInstantF64("scroll", x: 0, y: start) }
        settle(rt, at: 1)
        #expect(rt.scrollOffset64(forKey: "scroll").y == start)
        #expect(rt.keyDown(KeyEvent(key: .pageDown), at: 2))
        settle(rt, at: 2)
        #expect(rt.scrollOffset64(forKey: "scroll").y == start + 108)
        #expect(rt.keyDown(KeyEvent(key: .pageUp), at: 3))
        settle(rt, at: 3)
        #expect(rt.scrollOffset64(forKey: "scroll").y == start)
        #expect(rt.keyDown(KeyEvent(key: .end), at: 4))
        settle(rt, at: 4)
        #expect(rt.scrollOffset64(forKey: "scroll").y == Self.base + 20 + 640 - 120)
        #expect(rt.keyDown(KeyEvent(key: .home), at: 5))
        settle(rt, at: 5)
        #expect(rt.scrollOffset64(forKey: "scroll").y == 0)
    }

    @Test func distinguishesOnePointRowsClicksAndWheelStepsAt320MillionPoints() throws {
        var reports: [ScrollPos] = []
        let rt = document { reports.append($0) }
        settle(rt, at: 0)
        let expectedMax = Self.base + 540
        #expect(rt.scrollMaxF64(forKey: "scroll")?.y == expectedMax)
        #expect(rt.scrollMaxF64(forKey: "absent") == nil)
        rt.update(at: 1) { _, tx in tx.scrollToYF64("scroll", Self.base) }
        settle(rt, at: 1)
        let list = try #require(rt.virtualLists.values.first)
        #expect(list.isRebased)
        #expect(list.lastMountedRange.count < 30)
        #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == Self.base)
        #expect(rt.scrollMaxF64(forKey: "r10001")?.y == expectedMax)
        for row in 0...2 {
            let item = try #require(rt.element(byKey: "r\(10_000 + row)"))
            #expect(item.rect[1] == Float(row))
        }

        let point = Vec2(40, 1.5)
        rt.pointerDown(at: point, at: 2)
        rt.pointerUp(at: point, at: 2.01)
        settle(rt, at: 2.02)
        #expect(rt.state.last == 10_001)

        rt.wheelEvent(WheelEvent(dy: -1, precise: true).at(40, 40), now: 3)
        settle(rt, at: 3)
        #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == Self.base + 1)
        #expect(rt.element(byKey: "r10001")?.rect[1] == 0)
        #expect(rt.element(byKey: "r10002")?.rect[1] == 1)
        #expect(reports.contains { $0.offset64.y == Self.base + 1 && $0.max64.y == expectedMax && $0.source == .direct })
        rt.pointerDown(at: point, at: 4)
        rt.pointerUp(at: point, at: 4.01)
        settle(rt, at: 4.02)
        #expect(rt.state == [10_001, 10_002])
    }

    @Test func authoredCoordinatesPreserveFractionalOffsetsAndClampToExactTail() {
        let rt = document()
        settle(rt, at: 0)
        for (index, y) in [Self.base + 0.25, Self.base + 2.5, Self.base + 2.75, Self.base + 800].enumerated() {
            let time = Double(index + 1)
            rt.update(at: time) { _, tx in tx.scrollToYF64("scroll", y) }
            settle(rt, at: time)
            #expect(rt.scrollOffset64(forKey: "scroll").y == min(y, Self.base + 540))
        }
        rt.update(at: 6) { _, tx in tx.scrollToAnchor(ScrollAnchor("r10004", localOffset: 0.5)) }
        settle(rt, at: 6)
        #expect(rt.scrollOffset64(forKey: "scroll").y == Self.base + 4.5)
        #expect(rt.element(byKey: "r10004")?.rect[1] == -0.5)
    }

    @Test func siblingAndWrapperLayoutsKeepTheirOriginalSpacers() throws {
        for shape in 0...2 {
            let rt = Runtime<Int>(state: shape, viewport: Vec2(200, 100)) { shape, _ in
                let rows: El<Int> = col().wFull().growth().virtualRows(count: 10_000, estimatedRowHeight: 40,
                    key: { _, row in "r\(row)" }, build: { _, _ in el().h(40).wFull() })
                let scroll: El<Int> = col().size(200, 100).key("vp").scrollY(stickBottom: false)
                switch shape {
                case 0: return scroll.child(rows.key("rows")).child(el().key("footer").h(40))
                case 1: return scroll.child(rows.key("first")).child(rows.key("second"))
                default: return scroll.child(col().wFull().growth().child(rows.key("rows")))
                }
            }
            settle(rt, at: 0)
            #expect(!rt.virtualLists.isEmpty)
            #expect(rt.virtualLists.values.allSatisfy { !$0.isRebased })
            #expect((rt.scrollMaxF64(forKey: "vp")?.y ?? 0) >= 399_900)
            if shape == 0 {
                let footer = try #require(rt.element(byKey: "footer"))
                #expect(footer.rect[1] >= 400_000)
            }
        }
    }

    @Test func zeroOverscanDoesNotRetryInsideGaps() {
        var list = RuntimeVirtualListState()
        list.lastKeys = ["a", "b", "c"]
        list.gap = 5
        list.overscanOverride = (0, 0)
        let prefix = list.computeOffsets(estimated: 10).prefix
        list.lastMountedRange = 1..<2
        #expect(!list.leavesVisibleGap(offset: 11, viewport: 18, prefix: prefix, pinned: false))
        #expect(!list.needsWindow(offset: 11, viewport: 18, prefix: prefix, count: 3, pinned: false))
        #expect(list.leavesVisibleGap(offset: 9, viewport: 18, prefix: prefix, pinned: false))
        #expect(list.needsWindow(offset: 11, viewport: 20, prefix: prefix, count: 3, pinned: false))
    }

    @Test func tallPinnedRowsRespectThePixelCeilingAndNeverStall() {
        var list = RuntimeVirtualListState()
        list.lastKeys = (0..<100).map(String.init)
        let prefix = list.computeOffsets(estimated: 300).prefix
        let full = list.overscanWindow(offset: 0, viewport: 100, prefix: prefix, count: 100,
                                        indexed: true, pinnedIndices: [], pinned: true)
        #expect(full.mounted == 96..<100)
        list.wantsMoreFrames = true
        list.lastMountedSnapshot = .init(mountedKeys: ["99"], range: 99..<100,
                                         topSpacerH: prefix[99], botSpacerH: 0, padTop: 0, padBottom: 0)
        let next = list.overscanWindow(offset: 0, viewport: 100, prefix: prefix, count: 100,
                                        indexed: true, pinnedIndices: [], pinned: true)
        #expect(next.mounted == 98..<100)
        #expect(next.missing == 2)
    }
}
