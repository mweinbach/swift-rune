import Foundation
import Testing
@testable import Rune

@Suite("Reader scroll commands and precise viewport reports")
struct AccessibilityScrollTests {
    private static let span: Float = 67_108_864

    private func board() -> Runtime<Void> {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 200)) { _, _ in
            col().size(240, 200).child(
                col().key("board").size(200, 160).scrollXY()
                    .child(el().size(Self.span, Self.span).minW(Self.span).minH(Self.span))
            )
        }
        settle(rt)
        return rt
    }

    private func settle(_ rt: Runtime<Void>) {
        let time = rt.currentTime
        for frame in 1...32 {
            _ = rt.frame(at: time + Double(frame) / 60)
            if !rt.hasPendingCommit && !rt.isAnimating { break }
        }
    }

    private func send(_ rt: Runtime<Void>, _ key: String, _ action: AccessibilityAction,
                      _ value: AccessibilityActionValue? = nil) throws {
        let sent = rt.accessibilityAction(key, action, value: value, at: rt.currentTime)
        try #require(sent)
        settle(rt)
    }

    private func find(_ id: String, in node: AccessibilityNode) -> AccessibilityNode? {
        if node.id == id { return node }
        for child in node.children {
            if let hit = find(id, in: child) { return hit }
        }
        return nil
    }

    @Test func rebasedListRetainsSubpointsAndStepsWhenAnItemIsSmallerThanOneFloatUlp() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 120)) { _, _ in
            let rows: El<Void> = col().key("rows").wFull().growth().instantChanges()
                .virtualOverscan(0).virtualRowsVersion(1)
                .virtualRows(count: 20_000, estimatedRowHeight: 65_536, key: { _, row in "r\(row)" }) { _, _ in
                    el().wFull().h(65_536)
                }
            return col().key("scroll").size(240, 120).scrollY(stickBottom: false).child(rows)
        }
        settle(rt)
        let targets: [Double] = [16_777_217, 20_000_001, 20_000_001.25, 33_554_433, 320_000_001, 1_073_741_824]
        for target in targets {
            try send(rt, "scroll", .setScrollOffset, .scrollOffset(x: 0, y: target))
            #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == target)
            let node = try #require(find("scroll", in: rt.accessibilitySnapshot()))
            #expect(node.verticalScroll?.offset == target)
            #expect(node.verticalScroll?.max == rt.scrollMaxF64(forKey: "scroll")?.y)
            #expect(node.horizontalScroll == nil)
            try send(rt, "scroll", .scrollDown, .scrollUnit(.item))
            #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == target + 40)
            try send(rt, "scroll", .scrollUp, .scrollUnit(.item))
            #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == target)
        }
        let base = 33_554_433.0
        try send(rt, "scroll", .setScrollOffset, .scrollOffset(x: 0, y: base))
        try send(rt, "scroll", .scrollDown, .scrollUnit(.page))
        #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == base + 108)
        try send(rt, "scroll", .scrollUp)
        #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == base)
        #expect(!rt.accessibilityAction("scroll", .scrollLeft))
    }

    @Test func boardPreservesBothAxesAndReportsChangesWithinOneFloatPosition() throws {
        let rt = board()
        let x = 20_000_001.0, y = 33_554_433.0
        try send(rt, "board", .setScrollOffset, .scrollOffset(x: x, y: y))
        let tree = rt.accessibilitySnapshot()
        let node = try #require(find("board", in: tree))
        #expect(node.horizontalScroll?.offset == x)
        #expect(node.verticalScroll?.offset == y)
        #expect(node.horizontalScroll?.max == rt.scrollMaxF64(forKey: "board")?.x)
        #expect(node.actions.contains(.scrollRight))
        #expect(node.actions.contains(.setScrollOffset))
        let changes = AccessibilityTreeState()
        _ = changes.diff(root: tree, windowTitle: "")
        try send(rt, "board", .setScrollOffset, .scrollOffset(x: x - 0.25, y: y + 0.25))
        let updated = rt.accessibilitySnapshot()
        let moved = try #require(find("board", in: updated))
        #expect(node.scrollX == moved.scrollX && node.scrollY == moved.scrollY)
        #expect(node.horizontalScroll?.offset == x && node.verticalScroll?.offset == y)
        #expect(moved.horizontalScroll?.offset == x - 0.25 && moved.verticalScroll?.offset == y + 0.25)
        #expect(changes.diff(root: updated, windowTitle: "")?.updatedNodes.contains { $0.id == "board" } == true)
        #expect(changes.diff(root: updated, windowTitle: "") == nil)
        try send(rt, "board", .setScrollOffset, .scrollOffset(x: x, y: y))
        let json = rt.accessibilityJSON()
        #expect(json.contains("20000001") && json.contains("33554433"))
        let expected = SIMD2(x, y)
        for unit in [AccessibilityScrollUnit.item, .page] {
            try send(rt, "board", .scrollRight, .scrollUnit(unit))
            #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(x + (unit == .item ? 40 : 180), y))
            try send(rt, "board", .scrollLeft, unit == .item ? .scrollUnit(unit) : nil)
            #expect(rt.scrollOffsetF64(forKey: "board") == expected)
            try send(rt, "board", .scrollDown, .scrollUnit(unit))
            #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(x, y + (unit == .item ? 40 : 144)))
            try send(rt, "board", .scrollUp, unit == .item ? .scrollUnit(unit) : nil)
            #expect(rt.scrollOffsetF64(forKey: "board") == expected)
        }
    }

    @Test func rightToLeftUsesPhysicalDirectionAndLogicalOffsets() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 60)) { _, _ in
            col().size(200, 60).child(row().dir(.rtl).key("rtl").size(200, 60).scrollX()
                .child(el().size(Self.span, 60).minW(Self.span)))
        }
        settle(rt)
        let start = 33_554_433.0
        try send(rt, "rtl", .setScrollOffset, .scrollOffset(x: start, y: 0))
        for unit in [AccessibilityScrollUnit.item, .page] {
            try send(rt, "rtl", .scrollRight, .scrollUnit(unit))
            #expect(rt.scrollOffsetF64(forKey: "rtl")?.x == start - (unit == .item ? 40 : 180))
            try send(rt, "rtl", .scrollLeft, .scrollUnit(unit))
            #expect(rt.scrollOffsetF64(forKey: "rtl")?.x == start)
        }
        #expect(!rt.accessibilityAction("rtl", .scrollDown))
    }

    @Test func setOffsetChecksBothAxesAndFoldsNegativeZero() throws {
        let rt = board()
        try send(rt, "board", .setScrollOffset, .scrollOffset(x: 50, y: 60))
        #expect(!rt.accessibilityAction("board", .setScrollOffset))
        #expect(!rt.accessibilityAction("board", .setScrollOffset, value: .number(3)))
        for invalid in [Double.nan, .infinity, -.infinity] {
            #expect(!rt.accessibilityAction("board", .setScrollOffset, value: .scrollOffset(x: invalid, y: 10)))
            #expect(!rt.accessibilityAction("board", .setScrollOffset, value: .scrollOffset(x: 10, y: invalid)))
        }
        settle(rt)
        #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(50, 60))
        try send(rt, "board", .setScrollOffset, .scrollOffset(x: -0.0, y: -500))
        let offset = try #require(rt.scrollOffsetF64(forKey: "board"))
        #expect(offset.x.bitPattern == 0 && offset.y.bitPattern == 0)
    }

    @Test func oneReaderTurnPreservesBothAxesAndAccumulatesRelativeSteps() throws {
        let rt = board()
        let link = AccessibilityLink()
        link.activate()
        let published = try #require(link.service(runtime: rt, windowTitle: "Board"))
        let fence = SemanticActionFence.generation(published.revision)
        let x = 20_000_001.25, y = 33_554_433.5
        try rt.enqueueSemanticScrollOffset("board", x: x, y: nil, fence: fence)
        try rt.enqueueSemanticScrollOffset("board", x: nil, y: y, fence: fence)
        rt.drainSemanticActions(at: rt.currentTime)
        settle(rt)
        #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(x, y))
        link.enqueueAction(nodeID: "board", action: .scrollDown, data: .scrollUnit(.item))
        link.enqueueAction(nodeID: "board", action: .scrollRight, data: .scrollUnit(.page))
        link.enqueueAction(nodeID: "board", action: .scrollDown, data: .scrollUnit(.item))
        #expect(link.receive(runtime: rt))
        settle(rt)
        #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(x + 180, y + 80))
        #expect(rt.performAccessibilitySteps("board", x: -2, y: -1, at: rt.currentTime))
        settle(rt)
        #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(x, y + 40))
        #expect(throws: SemanticActionRejection.unsupported) {
            try rt.enqueueSemanticScrollOffset("board", x: nil, y: nil, fence: fence)
        }
        #expect(throws: SemanticActionRejection.unsupported) {
            try rt.enqueueSemanticScrollOffset("board", x: .nan, y: y, fence: fence)
        }
        link.deactivate()
        _ = link.receive(runtime: rt)
        link.activate()
        let next = try #require(link.service(runtime: rt, windowTitle: "Board"))
        #expect(throws: SemanticActionRejection.staleRevision(requested: published.revision, current: next.revision)) {
            try rt.enqueueSemanticScrollOffset("board", x: 0, y: nil, fence: fence)
        }
    }

    @Test func aSingleUnsupportedAxisRejectsTheWholeScroll() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 200)) { _, _ in
            col().key("field").size(200, 120).scrollY(stickBottom: false).child(el().h(500).minH(500))
        }
        settle(rt)
        let link = AccessibilityLink()
        link.activate()
        let revision = try #require(link.service(runtime: rt, windowTitle: "Vertical")?.revision)
        #expect(throws: SemanticActionRejection.unsupported) {
            try rt.enqueueSemanticScrollOffset("field", x: 0, y: nil, fence: .generation(revision))
        }
        #expect(!rt.performAccessibilitySteps("field", x: 2, y: 1, at: rt.currentTime))
        #expect(!rt.performAccessibilitySteps("field", x: 0, y: -3, at: rt.currentTime))
        settle(rt)
        #expect(rt.scrollOffsetF64(forKey: "field")?.y == 0)
    }

    @Test func twoPagesUseDirectionalSnapAndAccumulateInsideOneFrame() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 200)) { _, _ in
            col().key("vp").size(300, 200).scrollY(stickBottom: false).scrollSnapType(.yMandatory)
                .child(col().wFull().shrink(0).children((0..<5).map { i in
                    let item: El<Void> = el().wFull().h(200).shrink(0).key("s\(i)")
                    return i.isMultiple(of: 2) ? item.scrollSnapAlign(.start) : item
                }))
        }
        settle(rt)
        let link = AccessibilityLink()
        link.activate()
        _ = try #require(link.service(runtime: rt, windowTitle: "Pages"))
        for action in [AccessibilityAction.scrollDown, .scrollUp] {
            try send(rt, "vp", action)
            #expect(rt.scrollOffsetF64(forKey: "vp")?.y == (action == .scrollDown ? 400 : 0))
        }
        link.enqueueAction(nodeID: "vp", action: .scrollDown)
        link.enqueueAction(nodeID: "vp", action: .scrollDown)
        #expect(link.receive(runtime: rt))
        settle(rt)
        #expect(rt.scrollOffsetF64(forKey: "vp")?.y == 800)
    }

    @Test func aPageRespectsAlwaysStopsAndStartsFromTheGlideGoal() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 300)) { _, _ in
            col().key("vp").size(300, 300).scrollY(stickBottom: false).scrollSnapType(.yMandatory)
                .child(col().wFull().shrink(0).children([Float(100), 200, 200, 100, 300].enumerated().map { i, height in
                    let item: El<Void> = el().wFull().h(height).shrink(0).key("s\(i)").scrollSnapAlign(.start)
                    return i == 1 || i == 3 ? item.scrollSnapStop(.always) : item
                }))
        }
        settle(rt)
        try send(rt, "vp", .scrollDown)
        #expect(rt.scrollOffsetF64(forKey: "vp")?.y == 100)
        try send(rt, "vp", .scrollDown)
        #expect(rt.scrollOffsetF64(forKey: "vp")?.y == 300)
        rt.update { _, tx in tx.scrollToGlide("vp", x: 0, y: 0) }
        _ = rt.frame(at: rt.currentTime + 1.0 / 60)
        #expect((rt.scrollOffsetF64(forKey: "vp")?.y ?? 0) > 100)
        try send(rt, "vp", .scrollDown)
        #expect(rt.scrollOffsetF64(forKey: "vp")?.y == 100)
    }

    @Test func readerQueueRetainsBothPreciseCoordinatesAndRejectsExpiredGenerations() throws {
        let rt = board()
        let link = AccessibilityLink()
        link.activate()
        let published = try #require(link.service(runtime: rt, windowTitle: "Board"))
        let x = 20_000_001.25, y = 33_554_433.5
        link.enqueueAction(nodeID: "board", action: .setScrollOffset, data: .scrollOffset(x: x, y: y))
        #expect(link.receive(runtime: rt))
        settle(rt)
        #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(x, y))
        link.enqueueAction(nodeID: "board", action: .scrollDown, data: .scrollUnit(.item))
        #expect(link.receive(runtime: rt))
        settle(rt)
        #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(x, y + 40))
        link.deactivate()
        _ = link.receive(runtime: rt)
        link.activate()
        _ = link.service(runtime: rt, windowTitle: "Board")
        link.enqueueAction(nodeID: "board", action: .setScrollOffset,
                           data: .scrollOffset(x: 0, y: 0), revision: published.revision)
        _ = link.receive(runtime: rt)
        settle(rt)
        #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(x, y + 40))
    }
}
