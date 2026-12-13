import RuneMotion
import Testing
@testable import Rune

@Suite("Fold glide headers and viewport space")
struct FoldHeaderHoldTests {
    enum Wrap: CaseIterable {
        case full, padded, partial, preceding, soft, rounded, corners, horizontal, insetTail, nested
    }

    private static func row(_ open: Bool, _ wrap: Wrap, _ count: Int) -> El<Bool> {
        let tail = wrap == .insetTail
        let header: El<Bool> = el().key("hdr").wFull().h(tail ? 48 : 28).bg(.white)
        var group: El<Bool> = col().key("group").wFull().pt(tail ? 26 : 12)
        if wrap == .preceding {
            group = group.child(el().key("before-header").h(4).wFull())
        }
        group = group.child(tail ? header.stickyTopShowing(20) : header.stickyTop(0))
        switch wrap {
        case .soft: group = group.clipSoft(0)
        case .rounded: group = group.clipRounded(6)
        case .corners: group = group.clipCorners(tl: 4, tr: 4, br: 4, bl: 4)
        case .horizontal: group = group.clipX()
        default: break
        }
        var fold: El<Bool> = col().key("turn").wFull()
            .foldGlide(Spring(duration: 0.2, bounce: 0))
        if wrap == .padded || wrap == .partial { fold = fold.pb(16) }
        if !open { return fold.child(group) }
        var steps: El<Bool> = col().key("steps").wFull().children((0..<count).map { i in
            el().key("step-\(i)").wFull().h(28)
        })
        if wrap == .nested { steps = steps.growth() }
        if wrap == .partial { return fold.child(group).child(steps) }
        return fold.child(group.child(steps))
    }

    private func make(_ wrap: Wrap, initiallyOpen: Bool = false, before: Float = 620,
                      count: Int = 40) -> Runtime<Bool> {
        Runtime(state: initiallyOpen, viewport: Vec2(300, 600), pixelScale: 1) { open, _ in
            let stack: El<Bool> = col().key("stack").wFull().growth().children([
                el().key("before").wFull().h(before),
                Self.row(open, wrap, count),
                el().key("after").wFull().h(40)
            ])
            return col().key("scroll").size(300, 600).scrollY(stickBottom: true).child(stack)
        }
    }

    private func header(_ rt: Runtime<Bool>, _ wrap: Wrap, open: Bool = true) -> Runtime<Bool>.FoldLeadingHeader? {
        func input(_ el: El<Bool>) -> LayoutInputNode {
            LayoutInputNode(style: el.layout, children: el.children.map(input))
        }
        let row = Self.row(open, wrap, 40)
        let root: El<Bool> = col().sizeFull().child(row)
        let tree = input(root)
        let result = LayoutEngine.compute(root: tree, viewport: Vec2(300, 2400))
        return rt.foldLeadingTopHeader(in: row, layout: result.children[0], path: "/@turn")
    }

    @Test func onlyAFullUnclippedChainCanCounterTheFoldLift() throws {
        for wrap in [Wrap.full, .padded, .horizontal] {
            let rt = make(wrap, initiallyOpen: true)
            _ = rt.frame(at: 0)
            let candidate = try #require(header(rt, wrap))
            #expect(candidate.path == "/@turn/@group/@hdr")
            #expect(candidate.inset == 0)
        }
        for wrap in [Wrap.partial, .soft, .rounded, .corners, .preceding] {
            let rt = make(wrap)
            _ = rt.frame(at: 0)
            rt.update { open, _ in open = true }
            _ = rt.frame(at: 1.0 / 120)
            let candidate = header(rt, wrap)
            let held = rt.foldHeaders.values.contains { $0.hasSuffix("/@hdr") }
            #expect(candidate == nil, "invalid \(wrap) header")
            #expect(!held, "wrong counter-lift for \(wrap)")
        }
    }

    @Test func showingTailUsesEffectiveStickyInsetAndGlidesWithoutReversal() throws {
        let run = MotionGateRun(make(.insetTail), hz: 120)
        run.idle(0.1)
        run.step()
        let candidate = try #require(header(run.rt, .insetTail, open: false))
        #expect(candidate.inset == -28)
        var y = try #require(run.rt.element(byKey: "hdr")).rect[1]
        run.act("open") { rt in rt.update { open, _ in open = true } }
        for f in 0..<180 {
            run.step()
            let hdr = try #require(run.rt.element(byKey: "hdr"))
            #expect(hdr.visible[3] >= 20 - 0.5 - 1e-3, "frame \(f), visible \(hdr.visible)")
            #expect(hdr.rect[1] <= y + 0.5, "frame \(f), y \(y) -> \(hdr.rect[1])")
            y = hdr.rect[1]
        }
        let idle = !run.rt.isAnimating
        #expect(idle)
        #expect(abs(y + 28) < 0.5)
        let bad = run.finish().filter { ["jump", "reversal", "overshoot", "step-snap", "invariant"].contains($0.kind) }
        #expect(bad.isEmpty)
    }

    @Test func spareRoomIsConsumedBeforeASweepAndNestedStacksHaveOneOwner() throws {
        for wrap in [Wrap.full, .nested] {
            let rt = make(wrap, before: 32)
            _ = rt.frame(at: 0)
            rt.update { open, _ in open = true }
            _ = rt.frame(at: 1.0 / 120)
            let key = try #require(rt.growthRows.keys.first { $0.hasSuffix("/@turn") })
            let row = try #require(rt.growthRows[key]?.track)
            let end = try #require(row.stopAt)
            if wrap == .full {
                // 600 pt viewport, 32 before, 40 closed row and 40 after.
                #expect(abs(end - (40 + 488 + 320)) < 0.1)
                #expect(row.hasLift)
                #expect(row.currentLift() == 0)
            } else {
                #expect(abs(end - row.target) < 0.1)
                #expect(!row.hasLift)
            }
        }
    }
}
