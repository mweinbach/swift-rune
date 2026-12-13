import RuneMotion
import Testing
@testable import Rune

@Suite("Pinned fold motion across spare viewport space")
struct PinnedFoldGlideTests {
    private func session(_ count: Int, before: Float = 160, height: Float = 720,
                         sticky: Bool = false, open: Bool = false) -> Runtime<Bool> {
        Runtime(state: open, viewport: Vec2(300, height), pixelScale: 1) { open, _ in
            let header: El<Bool> = el().key("hdr").wFull().h(28).bg(.white)
            var group: El<Bool> = col().key("group").wFull().pt(26)
                .child(sticky ? header.stickyTop(0) : header)
            if open {
                group = group.child(col().key("steps").wFull().children((0..<count).map { i in
                    el().key("step-\(i)").wFull().h(28)
                }))
            }
            let stack: El<Bool> = col().key("stack").wFull().growth().children([
                el().key("before").wFull().h(before),
                col().key("turn").wFull().foldGlide(Spring(duration: 0.2, bounce: 0)).child(group),
                el().key("after").wFull().h(40)
            ])
            return col().key("scroll").size(300, height).scrollY(stickBottom: true).child(stack)
        }
    }

    private func y(_ rt: Runtime<Bool>, _ key: String) throws -> Float {
        try #require(rt.element(byKey: key)).rect[1]
    }

    @Test(arguments: [15, 18]) func fitsOrOverflowsSlightly(count: Int) throws {
        let run = MotionGateRun(session(count), hz: 120)
        _ = run.rt.frame(at: 0)
        run.idle(0.1)
        run.step()
        let firstHeader = try y(run.rt, "hdr")
        let firstBefore = try y(run.rt, "before")
        let gap = firstHeader - firstBefore
        var previous = firstHeader
        run.act("open") { rt in rt.update { open, _ in open = true } }
        for _ in 0..<180 {
            run.step()
            let header = try y(run.rt, "hdr")
            let before = try y(run.rt, "before")
            if count == 15 {
                #expect(abs(header - firstHeader) < 0.5)
                #expect(abs(before - firstBefore) < 0.5)
            } else {
                #expect(abs(header - before - gap) < 0.5)
                #expect(header <= previous + 0.5)
            }
            previous = header
        }
        if count == 18 { #expect(abs(previous - (firstHeader - 38)) < 0.5) }
        let idle = !run.rt.isAnimating
        #expect(idle)
        var kinds: Set<String> = ["jump", "stop-start", "reversal", "overshoot", "step-snap"]
        if count == 18 { kinds.insert("jerk") }
        let issues = run.finish().filter { kinds.contains($0.kind) }
        #expect(issues.isEmpty)
    }

    @Test func tallFoldUsesSpaceBeforeLifting() throws {
        let rt = session(40)
        _ = rt.frame(at: 0)
        for _ in 0..<4 { _ = rt.frame(at: rt.currentTime + 1.0 / 120) }
        let first = try y(rt, "hdr")
        var previous = try y(rt, "after")
        rt.update { open, _ in open = true }
        for _ in 0..<180 {
            _ = rt.frame(at: rt.currentTime + 1.0 / 120)
            let after = try y(rt, "after")
            if after < 679 {
                let current = try y(rt, "hdr")
                #expect(abs(current - first) < 0.5)
            }
            #expect(after >= previous - 0.5)
            previous = after
        }
        let idle = !rt.isAnimating
        #expect(idle)
        let turn = try #require(rt.element(byKey: "turn"))
        #expect(turn.rect[3] == 26 + 28 + 40 * 28)
    }

    @Test(arguments: [false, true]) func paddedFoldOccludesStepsAboveTheStickyHeaderWhileClosing(native: Bool) throws {
        let rt = session(40, before: 120, height: 260, sticky: true, open: true)
        _ = rt.frame(at: 0)
        let end = try #require(rt.scrollMaxExtents.values.first?.y)
        rt.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: end) }
        for _ in 0..<4 { _ = rt.frame(at: rt.currentTime + 1.0 / 120) }
        let header = try #require(rt.element(byKey: "hdr"))
        #expect(header.stuck > 400)
        rt.update { open, tx in open = false; tx.keepOnScreen("hdr") }
        for frame in 0..<120 {
            if native { _ = rt.renderFrame(at: rt.currentTime + 1.0 / 120) }
            else { _ = rt.frame(at: rt.currentTime + 1.0 / 120) }
            let headerTop = try y(rt, "hdr")
            for e in rt.elements() where e.key?.hasPrefix("step-") == true && e.visible[3] > 0.5 {
                #expect(e.visible[1] >= headerTop - 0.5, "frame \(frame) \(e.key ?? "") \(e.visible)")
            }
        }
        let idle = !rt.isAnimating
        #expect(idle)
    }

    @Test(arguments: [Float(620), Float(160)]) func stickyHeaderRemainsVisible(before: Float) throws {
        let run = MotionGateRun(session(40, before: before, height: 600, sticky: true), hz: 120)
        run.idle(0.1)
        run.step()
        var previous = try y(run.rt, "hdr")
        run.act("open") { rt in rt.update { open, _ in open = true } }
        for _ in 0..<180 {
            run.step()
            let hdr = try #require(run.rt.element(byKey: "hdr"))
            let unclipped = abs(hdr.visible[3] - 28) <= 0.501
            run.assertInvariant("group/hdr", ok: unclipped, detail: "sticky top header stays unclipped")
            #expect(unclipped)
            #expect(hdr.rect[1] <= previous + 0.5)
            previous = hdr.rect[1]
        }
        let idle = !run.rt.isAnimating
        #expect(idle)
        #expect(abs(previous) < 0.5)
        let issues = run.finish().filter { ["jump", "reversal", "overshoot", "step-snap", "invariant"].contains($0.kind) }
        #expect(issues.isEmpty)
    }
}
