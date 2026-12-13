import RuneMotion
import Testing
@testable import Rune

@Suite("Visible scroll anchor candidates")
struct ScrollAnchorCandidatesTests {
    private struct Message {
        var prepended = 0
        var rowHeight: Float = 100
        var interior: Float = 120
        var excluded = false
    }

    private func reader(_ initial: Message, reduced: Bool) -> Runtime<Message> {
        let rt = Runtime(state: initial, viewport: Vec2(400, 220), pixelScale: 1) { state, _ in
            let rows: El<Message> = col().key("rows").wFull().growth()
                .virtualRows(count: state.prepended + 1, estimatedRowHeight: 100, key: { s, i in
                    i < s.prepended ? "before\(i)" : "message"
                }, build: { s, i in
                    if i < s.prepended { return el().wFull().h(s.rowHeight) }
                    var message: El<Message> = col().wFull().child(el().key("lead").wFull().h(300))
                    if s.interior > 0 {
                        message = message.child(el().key("tool").wFull().h(s.interior).noScrollAnchor(s.excluded))
                    }
                    return message.child(text("Current passage").key("passage"))
                        .child(el().key("tail").wFull().h(600))
                })
            return col().key("scroll").size(400, 220).scrollY().scrollAnchor().child(rows)
        }
        rt.reducedMotion = reduced
        _ = rt.frame(at: 0)
        rt.update(at: 0.001) { _, tx in tx.scrollKeyTo("message/passage", at: 20) }
        for i in 1...20 { _ = rt.frame(at: Double(i) * 0.016) }
        return rt
    }

    private func position<T>(_ key: String, _ rt: Runtime<T>) throws -> Float {
        let item = try #require(rt.element(byKey: key))
        #expect(!item.exiting)
        return item.rect[1]
    }

    @Test(arguments: [true, false])
    func keepSurvivingPassageInsideATallVirtualRow(reduced: Bool) throws {
        let rt = reader(Message(), reduced: reduced)
        let before = try position("passage", rt)
        #expect(abs(before - 20) < 1)
        var t = 0.33
        for size: Float in [0, 120] {
            rt.update(at: t) { state, _ in state.interior = size }
            for frame in 1...20 {
                t += 0.016
                _ = rt.frame(at: t)
                let y = try position("passage", rt)
                #expect(abs(y - before) < 1, "Interior height \(size), frame \(frame), y \(y)")
            }
        }
    }

    @Test(arguments: [true, false])
    func simultaneousAboveAndInteriorChangesCompensateOnce(reduced: Bool) throws {
        let rt = reader(Message(prepended: 1, rowHeight: 200), reduced: reduced)
        let before = try position("passage", rt)
        #expect(abs(before - 20) < 1)
        rt.update(at: 0.33) { state, _ in
            state.rowHeight = 300
            state.interior = 0
        }
        for frame in 1...30 {
            _ = rt.frame(at: 0.33 + Double(frame) * 0.016)
            let y = try position("passage", rt)
            #expect(abs(y - before) < 1, "Frame \(frame), y \(y)")
        }
    }

    @Test(arguments: [true, false])
    func aLargePrependRestoresTheUnmountedMessageAndItsVisibleChild(alsoHide: Bool) throws {
        let rt = reader(Message(), reduced: true)
        let before = try position("passage", rt)
        #expect(abs(before - 20) < 1)
        rt.update(at: 0.33) { state, _ in
            state.prepended = 80
            if alsoHide { state.interior = 0 }
        }
        for frame in 1...30 { _ = rt.frame(at: 0.33 + Double(frame) * 0.016) }
        let y = try position("passage", rt)
        #expect(abs(y - before) < 1)
    }

    @Test func ineligibleInteriorElementDoesNotTakeTheAnchor() throws {
        let rt = reader(Message(interior: 60, excluded: true), reduced: true)
        rt.update(at: 0.33) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 320) }
        for i in 1...4 { _ = rt.frame(at: 0.33 + Double(i) * 0.016) }
        let before = try position("passage", rt)
        #expect(abs(before - 40) < 1)
        rt.update(at: 0.4) { state, _ in state.interior = 180 }
        for i in 1...20 { _ = rt.frame(at: 0.4 + Double(i) * 0.016) }
        let y = try position("passage", rt)
        #expect(abs(y - before) < 1)
    }

    @Test func firstWholeVirtualRowStillUsesItsListAnchor() throws {
        let rt = Runtime(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { added, _ in
            let stack: El<Int> = col().key("rows").wFull().growth().virtualRows(
                count: 40 + added, estimatedRowHeight: 40, key: { added, i in
                    i < added ? "p\(i)" : "r\(i - added)"
                }, build: { _, _ in el().wFull().h(40) }
            )
            return col().key("scroll").size(300, 200).scrollY().scrollAnchor().child(stack)
        }
        rt.reducedMotion = true
        _ = rt.frame(at: 0)
        rt.update(at: 0.001) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 400) }
        for i in 1...4 { _ = rt.frame(at: Double(i) * 0.016) }
        #expect(abs(try position("r10", rt)) < 0.5)
        rt.update(at: 0.07) { count, _ in count = 25 }
        for i in 1...20 { _ = rt.frame(at: 0.07 + Double(i) * 0.016) }
        #expect(abs(try position("r10", rt)) < 0.5)
    }

    @Test(arguments: [true, false])
    func skippedVirtualPlaceholderYieldsToFirstRealRow(indexed: Bool) throws {
        let keys = ["loading"] + (100..<130).map { "m\($0)" }
        let rt = Runtime(state: keys, viewport: Vec2(300, 200), pixelScale: 1) { state, _ in
            var rows: El<[String]> = col().key("rows").wFull().growth()
            if indexed {
                rows = rows.virtualRows(count: state.count, estimatedRowHeight: 40, key: { $0[$1] },
                                        build: { st, i in el().wFull().h(40).noScrollAnchor(st[i] == "loading") })
            } else {
                rows = rows.virtualize(40).children(state.map { key in
                    el().key(key).wFull().h(40).noScrollAnchor(key == "loading")
                })
            }
            return col().key("scroll").size(300, 200).scrollY().child(rows)
        }
        rt.reducedMotion = true
        _ = rt.frame(at: 0)
        #expect(abs(try position("m100", rt) - 40) < 0.5)
        rt.update(at: 0.01) { state, _ in state.insert(contentsOf: (85..<100).map { "m\($0)" }, at: 1) }
        for i in 1...20 { _ = rt.frame(at: 0.01 + Double(i) / 120) }
        #expect(abs(try position("m100", rt) - 40) < 0.5)
        #expect(abs(rt.scrollOffset(forKey: "scroll").y - 600) < 0.5)
        #expect((rt.element(byKey: "loading")?.rect[1] ?? -200) < -100)
    }
}

extension ScrollAnchorCandidatesTests {
    private func feed(excludeViewport: Bool = false) -> Runtime<[Int]> {
        let rt = Runtime(state: Array(0..<60), viewport: Vec2(280, 230), pixelScale: 1) { indices, _ in
            let content: El<[Int]> = col().key("rows").wFull().children(indices.map { index in
                el().key("r\(index)").wFull().h(20).shrink(0).noScrollAnchor(index == 7)
            })
            return col().key("list").size(280, 230).scrollY().scrollAnchor()
                .noScrollAnchor(excludeViewport).child(content)
        }
        rt.reducedMotion = true
        _ = rt.frame(at: 0)
        rt.update(at: 0.001) { _, tx in tx.scrollToInstant("list", x: 0, y: 110) }
        for i in 1...5 { _ = rt.frame(at: Double(i) * 0.016) }
        return rt
    }

    @Test func survivingSiblingIsPromotedAndRetainsItsOwnOffset() throws {
        let rt = feed()
        let before = try position("r8", rt)
        #expect(abs(before - 50) < 0.5)
        rt.update(at: 0.09) { rows, _ in
            rows.removeAll { $0 == 5 || $0 == 6 }
        }
        _ = rt.frame(at: 0.1)
        #expect(abs(try position("r8", rt) - before) < 0.5)
        #expect(abs(rt.scrollOffset(forKey: "list").y - 70) < 0.5)
    }

    @Test func disabledViewportDoesNotAdjustForRemovedRows() throws {
        let rt = feed(excludeViewport: true)
        rt.update(at: 0.09) { rows, _ in rows.removeFirst() }
        _ = rt.frame(at: 0.1)
        #expect(abs(try position("r8", rt) - 30) < 0.5)
        #expect(abs(rt.scrollOffset(forKey: "list").y - 110) < 0.5)
    }

    @Test func boundedChainOmitsExcludedRowsAndExplicitKeepReplacesIt() throws {
        let rt = feed()
        rt.captureKeepAnchorsBeforeCommit()
        let anchor = try #require(rt.scrollRequestsState.keeps.first)
        #expect(!anchor.explicit)
        #expect(anchor.fallbacks.count == 7)
        #expect(anchor.fallbacks.map(\.was) == [10, 50, 70, 90, 110, 130, 150])
        rt.pendingKeepOnScreenKeys = ["r9"]
        rt.captureKeepAnchorsBeforeCommit()
        let explicit = try #require(rt.scrollRequestsState.keeps.first)
        #expect(rt.scrollRequestsState.keeps.count == 1)
        #expect(explicit.explicit)
        #expect(explicit.fallbacks.isEmpty)
        #expect(abs(explicit.was - 70) < 0.5)
        #expect(rt.pendingKeepOnScreenKeys.isEmpty)
    }
}

extension ScrollAnchorCandidatesTests {
    private struct Conversation {
        enum OptOut { case list, viewport }
        var prepended = 0
        var optOut: OptOut?
    }

    @Test(arguments: [true, false])
    func listAndViewportCanOptOutOfDefaultPrependPreservation(andRestoreList list: Bool) throws {
        let optOut: Conversation.OptOut = list ? .list : .viewport
        let rt = Runtime(state: Conversation(optOut: optOut), viewport: Vec2(300, 200), pixelScale: 1) { state, _ in
            let rows: El<Conversation> = col().key("rows").wFull().growth()
                .virtualRows(count: state.prepended + 30, estimatedRowHeight: 20, key: { state, i in
                    i < state.prepended ? "a\(state.prepended - 1 - i)" : "b\(i - state.prepended)"
                }, build: { _, _ in el().wFull().h(20) })
                .noScrollAnchor(state.optOut == .list)
            return col().key("vp").size(300, 200).scrollY().child(rows)
                .noScrollAnchor(state.optOut == .viewport)
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)
        rt.update(at: 0.017) { state, _ in state.prepended = 2 }
        for i in 1...30 { _ = rt.frame(at: 0.017 + Double(i) * 0.016) }
        #expect(abs(try position("a1", rt)) < 0.5)
        #expect(abs(try position("b0", rt) - 40) < 0.5)
        #expect(abs(rt.scrollOffset(forKey: "vp").y) < 0.5)
        rt.update(at: 0.5) { state, _ in state.optOut = nil }
        _ = rt.frame(at: 0.51)
        let previous = try position("a1", rt)
        rt.update(at: 0.52) { state, _ in state.prepended = 5 }
        for i in 1...30 { _ = rt.frame(at: 0.52 + Double(i) * 0.016) }
        #expect(abs(try position("a1", rt) - previous) < 0.5)
        #expect(abs(try position("b0", rt) - 40) < 0.5)
        #expect(abs(rt.scrollOffset(forKey: "vp").y - 60) < 0.5)
    }

    @Test func emptyAndFullyExcludedListsRevealNewItems() throws {
        let rt = Runtime(state: [String](), viewport: Vec2(300, 150), pixelScale: 1) { keys, _ in
            let rows: El<[String]> = col().key("rows").wFull().growth()
                .virtualRows(count: keys.count, estimatedRowHeight: 30, key: { $0[$1] },
                             build: { _, _ in el().wFull().h(30).noScrollAnchor() })
            return col().key("vp").size(300, 150).scrollY().scrollAnchor().child(rows)
        }
        _ = rt.frame(at: 0)
        #expect(rt.virtualAnchor("rows") == nil)
        rt.update(at: 0.001) { keys, _ in keys = (0..<10).map { "r\($0)" } }
        _ = rt.frame(at: 0.016)
        #expect(rt.virtualAnchor("rows") == nil)
        rt.update(at: 0.017) { keys, _ in keys.insert(contentsOf: ["new0", "new1"], at: 0) }
        for i in 1...20 { _ = rt.frame(at: 0.017 + Double(i) * 0.016) }
        #expect(abs(try position("new0", rt)) < 0.5)
        #expect(abs(try position("r0", rt) - 60) < 0.5)
        #expect(abs(rt.scrollOffset(forKey: "vp").y) < 0.5)
    }

    @Test func clippedPaintedContentInATallRowKeepsPriority() throws {
        let rt = Runtime(state: false, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            let rows: El<Bool> = col().key("rows").wFull().growth()
                .virtualRows(count: 1, estimatedRowHeight: 700, key: { _, _ in "row" },
                             build: { _, _ in
                    col().wFull().child(el().key("photo").wFull().h(300).bg(.black))
                        .child(text("caption").key("caption")).child(el().wFull().h(400))
                })
            return col().key("vp").size(300, 200).scrollY().scrollAnchor().child(rows)
        }
        rt.reducedMotion = true
        _ = rt.frame(at: 0)
        rt.update(at: 0.001) { _, tx in tx.scrollKeyTo("row/caption", at: 20) }
        for i in 1...20 { _ = rt.frame(at: Double(i) * 0.016) }
        rt.captureKeepAnchorsBeforeCommit()
        let anchor = try #require(rt.scrollRequestsState.keeps.first)
        #expect(anchor.path == rt.element(byKey: "photo")?.path)
        #expect(abs(anchor.was + 280) < 0.5)
        #expect(abs(try position("caption", rt) - 20) < 0.5)
    }
}
