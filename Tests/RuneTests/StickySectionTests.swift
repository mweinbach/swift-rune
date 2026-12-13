// crates/rune/src/runtime/tests/thought_sticky.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Sticky section limits during disclosure and retargeting")
struct StickySectionTests {
    enum Collapse: CaseIterable {
        case virtualSections, overflowing, closingSibling, closingSlot, removingSibling, preview
    }

    private struct Sections {
        var shape: Collapse
        var closing = false
    }

    private static let spring = Spring(duration: 0.18, bounce: 0)

    private static func section(_ key: String, header: String, height: Float) -> El<Sections> {
        col().key(key).wFull()
            .child(el().key(header).wFull().h(28).bg(.white).stickyTop())
            .child(el().wFull().h(height - 28))
    }

    private static func slot(_ closing: Bool, height: Float) -> El<Sections> {
        let slot: El<Sections> = col().wFull().child(el().wFull().h(height))
        return closing ? slot.h(0) : slot
    }

    private static func content(_ state: Sections) -> El<Sections> {
        let first = section("first-section", header: "first-header", height: 300)
        switch state.shape {
        case .virtualSections:
            return col().key("sections").wFull().growth()
                .virtualRows(count: 4, estimatedRowHeight: 300, key: { _, i in "section-row-\(i)" }) { state, i in
                    switch i {
                    case 0, 2: el().wFull().h(28).bg(.white).stickyTop()
                    case 1: el().wFull().h(272)
                    default: col().wFull().foldGlide(spring).child(slot(state.closing, height: 972))
                    }
                }
                .virtualStickyHeaders(0, 2).virtualOverscan(10, 10)
        case .overflowing:
            let body = col().key("slot").wFull().child(first)
                .child(section("second-section", header: "second-header", height: 1000))
            return state.closing ? body.h(0) : body
        case .closingSibling:
            let lower = col().key("lower-row").wFull().foldGlide(spring).child(slot(state.closing, height: 1000))
            return col().wFull().child(first).child(col().key("lower-stack").wFull().growth().child(lower))
        case .closingSlot, .removingSibling, .preview:
            var body = col().key("content").wFull().child(first)
            if !state.closing || state.shape != .removingSibling {
                body = body.child(slot(state.closing && state.shape == .closingSlot, height: 1000).key("lower-slot"))
            }
            return state.closing && state.shape == .preview ? body.h(400) : body
        }
    }

    private func step<S>(_ rt: Runtime<S>, _ tick: inout Int, count: Int = 1) {
        for _ in 0..<count {
            _ = rt.frame(at: Double(tick) / 120)
            tick += 1
        }
    }

    private func outerShutting<S>(_ rt: Runtime<S>) throws -> Bool {
        let row = try #require(rt.element(byKey: "outer-row"))
        let entry = try #require(rt.growthRows["fold:" + row.path])
        return entry.track.isShuttingFold
    }

    private func bounds<S>(
        _ rt: Runtime<S>, virtual: Bool = false
    ) throws -> (header: ElementInfo, section: Float, bound: Float, sticky: Float) {
        let key = virtual ? "section-row-0" : "first-header"
        let header = try #require(rt.element(byKey: key))
        let node = try #require(rt.flatNodes.first { $0.path == header.path })
        let parent = rt.flatNodes[try #require(node.parentIndex)]
        let scroll = try #require(node.enclosingVScrollIndex)
        let outer = try #require(rt.element(byKey: "outer-row"))
        let parentRect = try #require(rt.presentedRectByPath[parent.path])
        let section = virtual ? parentRect.top + 300 : parentRect.bottom
        let bound = min(section, outer.rect[1] + outer.rect[3])
        let frame = rt.stickyFrame(.top(0), in: scroll, node: node, nodes: rt.flatNodes, parentStickyShift: .zero,
                                   rectOf: { rt.presentedRectByPath[$0.path] ?? $0.targetRect }, held: nil)
        return (header, section, bound, frame.boxBottom)
    }

    @Test(arguments: Collapse.allCases)
    func sectionKeepsItsOwnEnd(shape: Collapse) throws {
        let rt = Runtime<Sections>(state: Sections(shape: shape), viewport: Vec2(400, 600), pixelScale: 1) { state, _ in
            let outer = col().key("outer-row").wFull().foldGlide(Self.spring)
                .child(el().wFull().h(28)).child(Self.content(state))
            return col().key("scroll").size(400, 600).scrollY(stickBottom: true)
                .child(col().key("stack").wFull().growth().child(outer))
        }
        var tick = 0
        step(rt, &tick, count: 121)
        rt.update { state, _ in state.closing = true }
        var closing = 0
        for frame in 0..<120 {
            step(rt, &tick)
            let info = try bounds(rt, virtual: shape == .virtualSections)
            if try outerShutting(rt) { closing += 1 }
            #expect(info.sticky <= info.bound + 0.5, "frame \(frame)")
            #expect(info.header.rect[1] + info.header.rect[3] <= info.section + 0.5, "frame \(frame)")
        }
        #expect(closing > 0)
        #expect(rt.slice2State.foldSections.isEmpty)
    }

    private struct Heights { var first: Float, second: Float }

    private func retarget(first: Float, second: Float) -> Runtime<Heights> {
        Runtime(state: Heights(first: first, second: second), viewport: Vec2(400, 600), pixelScale: 1) { state, _ in
            func section(_ key: String, _ height: Float) -> El<Heights> {
                col().key(key + "-section").wFull()
                    .child(el().key(key + "-header").wFull().h(28).bg(.white).stickyTop())
                    .child(col().wFull().h(height).child(el().wFull().h(1500)))
                    .child(el().wFull().h(0).stickyTop())
            }
            let row = col().key("outer-row").wFull().foldGlide(Self.spring)
                .child(section("first", state.first)).child(section("second", state.second))
            let nested = col().wFull().foldGlide(Self.spring).child(col().wFull().growth().child(row))
            return col().key("scroll").size(400, 600).scrollY(stickBottom: true)
                .child(col().key("stack").wFull().growth().child(nested))
        }
    }

    @Test func secondShrinkRetainsFirstSectionsRemainingHeight() throws {
        let rt = retarget(first: 1000, second: 1000)
        var tick = 0
        step(rt, &tick, count: 121)
        rt.update { state, _ in state.first = 0; state.second = 500 }
        step(rt, &tick, count: 4)
        let initial = try #require(rt.element(byKey: "first-header"))
        #expect(abs(initial.rect[1]) < 0.5 && initial.visible[3] > 27.5)
        rt.update { state, _ in state.second = 0 }
        for frame in 0..<120 {
            step(rt, &tick)
            let header = try #require(rt.element(byKey: "first-header"))
            #expect(abs(header.rect[1]) < 0.5 && header.visible[3] > 27.5, "frame \(frame): \(header.rect)")
        }
        #expect(rt.slice2State.foldSections.isEmpty)
    }

    @Test func restoredSectionDoesNotBorrowItsSiblingsShrink() throws {
        let rt = retarget(first: 500, second: 1500)
        var tick = 0
        step(rt, &tick, count: 121)
        rt.update { state, _ in state.first = 0; state.second = 0 }
        step(rt, &tick, count: 4)
        rt.update { state, _ in state.first = 500 }
        var closing = 0
        for frame in 0..<120 {
            step(rt, &tick)
            let info = try bounds(rt)
            if try outerShutting(rt) { closing += 1 }
            #expect(info.sticky <= info.bound + 0.5, "frame \(frame)")
            if info.bound <= 0 { #expect(info.header.visible[3] < 0.5) }
        }
        #expect(closing > 0)
        #expect(rt.slice2State.foldSections.isEmpty)
    }

    @Test func pinnedRowsInRebasedListsStopAtTheirSectionBoundary() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 128), pixelScale: 1) { _, _ in
            let rows: El<Void> = col().key("rows").wFull().growth().instantChanges().virtualOverscan(0)
                .virtualRowsVersion(1)
                .virtualRows(count: 10_020, estimatedRowHeight: 32, key: { _, i in "r\(i)" }) { _, i in
                    el().wFull().h(i < 10_000 ? 32_000 : 32)
                }
                .virtualRowHeights { _, i in i < 10_000 ? 32_000 : 32 }
                .virtualRowHeightsVersion(1)
                .virtualStickyHeaders(10_000, 10_005, 10_010)
            return col().key("scroll").sizeFull().scrollY().child(rows)
        }
        var tick = 0
        step(rt, &tick, count: 8)
        for y in [112.0, 151, 154, 158] {
            rt.update { _, tx in tx.scrollToInstantF64("scroll", x: 0, y: 320_000_000 + y) }
            step(rt, &tick, count: 8)
            let header = try #require(rt.element(byKey: "r10000"))
            let next = try #require(rt.element(byKey: "r10005"))
            #expect(rt.virtualLists.values.first?.isRebased == true)
            #expect(abs(next.rect[1] - Float(160 - y)) < 0.01)
            #expect(abs(header.rect[1] - Float(min(0, 128 - y))) < 0.01)
            #expect(header.rect[1] + header.rect[3] <= next.rect[1] + 0.01)
        }
    }
}
