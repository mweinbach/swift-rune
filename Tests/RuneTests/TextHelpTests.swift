import Testing
@testable import Rune

@MainActor
@Suite struct TextHelpTests {
    private func center(_ r: SIMD4<Float>) -> Vec2 {
        Vec2((r.x + r.z) * 0.5, (r.y + r.w) * 0.5)
    }

    @discardableResult
    private func draw(_ rt: Runtime<Int>, _ native: Bool, _ now: Double) -> Int {
        if native { return rt.renderFrame(at: now).instances.count }
        return rt.frame(at: now).primitives.count
    }

    @Test(arguments: [false, true])
    func textRangeGetsItsOwnAnchorDelayAndSide(_ native: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(320, 220), pixelScale: 2) { _, _ in
            col().wFull().hFull().p(40).child(
                text("AAAA BBBB CCCC DDDD").key("doc").w(230)
                    .help("fallback")
                    .textHelp(0..<14, "early")
                    .textHelps([TextHelp(5..<9, "Diagnostic on BBBB").side(.top).delay(0.12)])
            )
        }
        rt.reducedMotion = true
        rt.helpDelay = 0.8
        let before = draw(rt, native, 0)
        let hit = try #require(rt.helpState.hits.first(where: { $0.text == "Diagnostic on BBBB" }))
        let point = center(hit.rect)
        #expect(hit.rect.z - hit.rect.x < 80)
        rt.pointerMove(to: point, at: 0)
        draw(rt, native, 0.01)
        draw(rt, native, 0.06)
        #expect(rt.helpTooltip() == nil)
        let after = draw(rt, native, 0.16)
        #expect(rt.helpTooltip()?.text == "Diagnostic on BBBB")
        #expect(rt.helpState.drawn?.anchor == hit.rect)
        #expect(rt.helpState.drawn?.side == .top)
        #expect(after > before)
        rt.pointerMove(to: Vec2(250, point.y), at: 0.17)
        draw(rt, native, 0.18)
        draw(rt, native, 1.02)
        #expect(rt.helpTooltip()?.text == "fallback")
    }

    @Test(arguments: [false, true])
    func overlappingLinesAnchorToTheirUnion(_ native: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(310, 210), pixelScale: 1.5) { _, _ in
            col().wFull().hFull().p(20).child(
                text("short line\na much longer label\nend").key("doc").w(220).textHelp(2..<32, "Range")
            )
        }
        rt.reducedMotion = true
        rt.helpDelay = 0.05
        draw(rt, native, 0)
        let hits = rt.helpState.hits.filter { $0.text == "Range" }.map { $0.rect }
        #expect(hits.count == 3)
        let first = try #require(hits.first)
        let last = try #require(hits.last)
        rt.pointerMove(to: center(last), at: 0)
        draw(rt, native, 0.01)
        draw(rt, native, 0.1)
        #expect(rt.helpTooltip()?.text == "Range")
        let anchor = try #require(rt.helpState.drawn?.anchor)
        #expect(anchor.y == first.y && anchor.w == last.w)
        #expect(anchor.z == hits.map { $0.z }.max())
    }

    @Test(arguments: [false, true])
    func waitingIgnoresJitterButRestartsAfterAccumulatedMotion(_ native: Bool) {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(260, 170), pixelScale: 1) { _, _ in
            col().wFull().hFull().p(20).child(
                el().size(110, 60).help("Rested").helpDelay(0.5)
            )
        }
        rt.reducedMotion = true
        draw(rt, native, 0)
        rt.pointerMove(to: Vec2(30, 30), at: 0)
        draw(rt, native, 0.01)
        #expect(!rt.helpTargetChanges(at: Vec2(32, 30)))
        rt.pointerMove(to: Vec2(32, 30), at: 0.1)
        draw(rt, native, 0.1)
        #expect(rt.helpTargetChanges(at: Vec2(32, 31)))
        rt.pointerMove(to: Vec2(32, 31), at: 0.2)
        draw(rt, native, 0.2)
        rt.pointerMove(to: Vec2(31, 30), at: 0.4)
        draw(rt, native, 0.4)
        draw(rt, native, 0.62)
        #expect(rt.helpTooltip() == nil)
        draw(rt, native, 0.7)
        #expect(rt.helpTooltip()?.text == "Rested")
    }

    @Test(arguments: [false, true])
    func nativeRegionsPreserveEdgesAndSkipDrawnTips(_ native: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(260, 170), pixelScale: 2) { _, _ in
            col().wFull().hFull().p(20).child(text("alpha beta").textHelp(6..<10, "Second"))
        }
        rt.nativeHelp = true
        draw(rt, native, 0)
        let hit = try #require(rt.helpState.hits.first)
        #expect(rt.helpRegions().first?.rect == hit.rect)
        let region = try #require(rt.helpRegionsList().first?.0)
        #expect(region.left == hit.rect.x && region.top == hit.rect.y)
        #expect(region.right == hit.rect.z && region.bottom == hit.rect.w)
        let point = center(hit.rect)
        #expect(!rt.helpTargetChanges(at: point))
        rt.pointerMove(to: point, at: 0)
        draw(rt, native, 1)
        #expect(rt.helpTooltip() == nil)
    }

    @Test func invalidOrSecureHelpDoesNotAllocateTextHelp() {
        let plain: El<Int> = text("café")
            .textHelp(0..<0, "empty")
            .textHelp(0..<2, "")
            .textHelp(0..<4, "mid scalar")
            .textHelp(99..<120, "out of bounds")
        #expect(plain.textHelpRanges.isEmpty)
        #expect(plain._cold == nil)
        let valid = plain.textHelp(0..<120, "clamped")
        #expect(valid.textHelpRanges.first?.range == 0..<5)
        #expect(valid.secure().textHelpRanges.isEmpty)
        #expect(plain.secure().textHelp(0..<3, "private").textHelpRanges.isEmpty)
        let box: El<Int> = el().size(20, 20).textHelp(0..<4, "ignored")
        #expect(box.textHelpRanges.isEmpty)
    }

    @Test(arguments: [false, true])
    func descendantTitleOnlyWhenNamedChildIsTruncated(_ native: Bool) {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(310, 210), pixelScale: 2) { _, _ in
            col().wFull().hFull()
                .child(col().key("short").child(text("Title").key("name").w(120).ellipsis())
                    .helpWhenDescendantTruncated("name", "Short", "description"))
                .child(col().key("long").child(text("Title that will not fit").key("name").w(30).ellipsis())
                    .helpWhenDescendantTruncated("name", "Full"))
        }
        draw(rt, native, 0)
        #expect(rt.helpState.hits.first(where: { $0.key == "short" })?.text == "description")
        #expect(rt.helpState.hits.first(where: { $0.key == "long" })?.text == "Full")
    }
}
