import RuneMotion
import Testing
@testable import Rune

@Suite("Launching into a scrolling viewport", .serialized)
struct LaunchedScrollTests {
    // Flights use positive scroll distances in Swift. Rust's pass() supplies the
    // opposite screen translation and rounds its correction to 1/1000 pt.
    private struct Flight {
        var launch = LaunchScroll(position: Vec2(0, 100), reported: Vec2(0, 100))

        @discardableResult
        mutating func paint(_ frame: Int, _ travel: Float, _ y: Float, _ commit: UInt64) -> Float {
            let fix = launch.correction(at: Double(frame) / 100, offset: Vec2(0, y),
                                        travel: Vec2(travel, travel), commit: commit)
            return (fix.y * 1000).rounded() / 1000
        }
    }

    @Test func ridesGlidesAndBlendsAwayTheJumpOnCommit() {
        var f = Flight()
        #expect(f.paint(0, 0, 100, 1) == 0)
        #expect(f.paint(1, 0.2, 110, 1) == 0)
        #expect(f.paint(2, 0.4, 120, 2) == 0)
        #expect(f.paint(3, 0.5, 130, 2) == 0)
        #expect(f.paint(4, 0.6, 180, 3) == 16)
        #expect(f.paint(5, 0.75, 185, 3) == 10)
        #expect(f.paint(6, 1, 187, 3) == 0)
    }

    @Test func takeoffRepaintHoldsItsSourcePosition() {
        var f = Flight()
        #expect(f.paint(0, 0, 100, 1) == 0)
        #expect(f.paint(0, 0, 140, 1) == 40)
        #expect(f.paint(1, 0.2, 150, 1) == 32)
    }

    @Test func theLastRepaintSetsTheSpeedForTheNextCommit() {
        var f = Flight()
        f.paint(0, 0, 100, 1)
        f.paint(1, 0.2, 110, 1)
        f.paint(2, 0.4, 110, 1)
        #expect(f.paint(2, 0.4, 120, 1) == 0)
        #expect(f.paint(3, 0.5, 130, 2) == 0)
    }

    @Test func consecutiveCommitsTrackDecelerationBeforeAJump() {
        var f = Flight()
        f.paint(0, 0, 100, 1)
        f.paint(1, 0.1, 120, 1)
        #expect(f.paint(2, 0.2, 125, 2) == 0)
        #expect(f.paint(3, 0.3, 130, 3) == 0)
        #expect(f.paint(4, 0.5, 175, 4) == 20)
    }

    @Test func commitContinuationIsIndependentPerAxis() {
        var ride = LaunchRide(.zero)
        ride.advance(at: 0, offset: .zero, commit: 1)
        ride.advance(at: 0.125, offset: Vec2(-20, 10), commit: 1)
        let delta = ride.advance(at: 0.1875, offset: Vec2(-40, 5), commit: 2)
        #expect(delta == Vec2(10, 0))
        #expect(ride.correction(travel: Vec2(0.25, 0.5)) == Vec2(-7.5, -2.5))
    }

    private func paint<S>(_ rt: Runtime<S>, _ time: Double, native: Bool) {
        if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
    }

    @Test(arguments: [false, true])
    func launchAndGrowthSettleExactlyOnceThroughCapture(native: Bool) throws {
        struct State {
            var sent = false
            var settled = 0
        }
        let rt = Runtime(state: State(), viewport: Vec2(240, 180), pixelScale: 2) { s, _ in
            var list: El<State> = col().key("list").growth().wFull()
                .child(el().key("row-0").h(24).wFull().child(text("zero")))
            if s.sent {
                list = list.child(el().key("Bubble").pixelSnap(false).h(36).wFull()
                    .onGrowthSettled { state in state.settled += 1 }
                    .child(text("launched message")))
            }
            return col().size(240, 180)
                .child(col().key("viewport").size(240, 120).scrollY(stickBottom: true).child(list))
                .child(el().key("Composer").size(240, 32).child(text("draft")))
        }
        paint(rt, 0, native: native)
        rt.update { s, tx in
            s.sent = true
            tx.launch("Composer", to: "Bubble")
        }
        paint(rt, 1.0 / 120, native: native)
        #expect(rt.isAnimating)
        #expect(rt.element(byKey: "Bubble")?.flying == true)
        _ = try rt.prepareSubtreeCapture("viewport").get()
        for i in 1...120 {
            paint(rt, 1.0 / 120 + Double(i) / 60, native: native)
            if !rt.isAnimating { break }
        }
        #expect(rt.launchedFlightIds.isEmpty)
        #expect(rt.state.settled == 1)
    }

    @Test(arguments: [false, true])
    func theWholeFlightFollowsTheWheelAndIgnoresCapture(native: Bool) throws {
        func launch() -> Runtime<Bool> {
            let rt = Runtime(state: false, viewport: Vec2(240, 200), pixelScale: 2) { sent, _ in
                var list: El<Bool> = col().key("viewport").size(240, 150).scrollY()
                    .child(el().wFull().h(40).shrink(0))
                if sent {
                    list = list.child(el().key("Bubble").size(140, 30).shrink(0).pixelSnap(false)
                        .bg(.white).child(text("launched message")))
                }
                return col().size(240, 200)
                    .child(list.child(el().wFull().h(480).shrink(0)))
                    .child(el().key("Composer").size(240, 32).child(text("draft")))
            }
            paint(rt, 0, native: native)
            rt.update(at: 0.01) { s, tx in
                s = true
                tx.launch("Composer", to: "Bubble")
            }
            paint(rt, 0.01, native: native)
            return rt
        }
        let still = launch(), moved = launch(), captured = launch()
        let commits = moved.commitCount
        for time in [0.03, 0.05, 0.07] {
            for rt in [moved, captured] {
                rt.wheel(WheelEvent(dy: -10), at: Vec2(80, 90), now: time - 0.001)
            }
            for rt in [still, moved, captured] { paint(rt, time, native: native) }
            let a = try #require(still.element(byKey: "Bubble"))
            let b = try #require(moved.element(byKey: "Bubble"))
            let c = try #require(captured.element(byKey: "Bubble"))
            try #require(a.flying && b.flying && c.flying)
            let dy = moved.scrollOffset(forKey: "viewport").y
            #expect(dy > 0)
            #expect(moved.commitCount == commits)
            #expect(abs(a.rect[1] - b.rect[1] - dy) < 0.05)
            #expect(abs(b.carriedScrolled[1] - dy) < 0.05)
            #expect(b.rect == c.rect)
            #expect(b.carriedScrolled == c.carriedScrolled)
            _ = try captured.prepareSubtreeCapture("viewport").get()
        }
    }
    @Test func tallLaunchUnrollsUnderAStickyHeaderAndOutOfTheEditor() throws {
        let lines = (0..<30).map { "line-\($0) asdfhjkasdasjkdhfaksdjfhaksjdhfa" }.joined(separator: "\n")
        let style = TextStyle(size: 13, weight: 440).lh(20)
        let rt = Runtime(state: false, viewport: Vec2(400, 600), pixelScale: 1) { sent, _ in
            var list: El<Bool> = col().key("timeline").wFull().growth()
            for n in 1...(sent ? 2 : 1) {
                let fill = Float(n == 1 ? 0.2 : 0.25)
                let bubble: El<Bool> = col().key("bubble").w(240).bg(Color(r: fill, g: fill, b: fill, a: 1)).p(8)
                    .child(text(lines).font(style).color(.white))
                list = list.child(col().key("u-\(n)").wFull().child(bubble))
            }
            let scroll: El<Bool> = col().key("scroll").wFull().grow(1).shrink(1)
                .scrollY(stickBottom: true)
                .scrollFade(.strength(16).linear().fullAt(0.01).belowSticky())
                .child(el().key("hdr").wFull().h(48).bg(.black).stickyTop(0)).child(list)
            let composer: El<Bool> = col().key("editor-scroll").wFull().h(sent ? 56 : 180).scrollY()
                .child(text(sent ? "" : lines).key("prompt").font(style).color(.white))
            return col().key("root").size(400, 600).child(scroll).child(composer)
                .child(el().key("toolbar").wFull().h(40))
        }
        for i in 0...4 { _ = rt.renderFrame(at: Double(i) / 60) }
        rt.update { sent, tx in
            sent = true
            tx.motion(Spring(duration: 0.2, bounce: 0))
            tx.followEdge()
            tx.unclippedFlights()
            tx.launch("prompt", to: "u-2/bubble")
        }
        var flew = false, top = false, bottom = false
        for i in 5..<65 {
            let frame = rt.renderFrame(at: Double(i) / 60)
            let bubble = try #require(rt.elements().first { selectsElementSelector("u-2/bubble", path: $0.path, key: $0.key) })
            guard bubble.flying else { continue }
            flew = true
            #expect(bubble.visible[3] <= 0.5 || bubble.visible[1] >= 47.5)
            for instance in frame.instances {
                let widths = unpackFade(instance.fade).width
                if instance.clip.y >= 47.5 && widths.y < -1 { top = true }
                if instance.clip.w < 600 && widths.w < -1 { bottom = true }
            }
        }
        #expect(flew)
        #expect(top)
        #expect(bottom)
    }
}
