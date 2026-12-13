import RuneMotion
import Testing
@testable import Rune

@Suite("Virtual tail closing rows, dock changes and timer mounts")
struct VirtualTailExitTests {
    enum Removal: CaseIterable {
        case geometry, ink, instant
    }

    @Test(arguments: Removal.allCases)
    func closingRowsStayAwakeAndInkFadesDuringItsHold(_ removal: Removal) throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(280, 180), pixelScale: 1) { gone, _ in
            let rows: El<Bool> = col().key("rows").wFull().growth().virtualize(30)
                .child(el().key("earlier").wFull().h(320))
                .children(gone ? [] : [el().key("retry").wFull().h(30).bg(.white)])
                .child(el().key("working").wFull().h(20))
            return col().wFull().hFull().scrollY(stickBottom: true).child(rows)
        }
        rt.motionNeedsCause = true
        rt.poll = { gone, t, tx in
            guard t >= 0.5, !gone else { return false }
            gone = true
            if removal == .geometry { tx.growVisibleTail("rows") }
            else { tx.growVisibleTailWithInk("rows") }
            if removal == .instant { tx.instant() }
            return true
        }
        for i in 0..<30 { _ = rt.frame(at: Double(i) / 60) }
        let retry = try #require(rt.flatNodes.first { $0.key == "retry" })
        func height() -> Float { rt.growthRows["growth:\(retry.path)"]?.track.h ?? 0 }
        _ = rt.frame(at: 0.5)
        let first = height()
        switch removal {
        case .instant:
            #expect(first == 0)
            return
        case .ink:
            #expect(first > 29)
            let exiting = rt.scene.isExiting(retry.nodeId)
            let fading = rt.scene.store.isAnimating(retry.nodeId, Props.PRESENCE)
            #expect(exiting && fading)
        case .geometry:
            #expect(first < 30 && first > 20)
        }
        var earlyIdle: [Int] = []
        var frames = 0
        while height() > 0 && frames < 400 {
            if !rt.isAnimating { earlyIdle.append(frames) }
            frames += 1
            _ = rt.frame(at: 0.5 + Double(frames) / 60)
            if removal == .ink && frames == 6 {
                let opacity = try #require(rt.scene.presented(retry.nodeId)).opacity
                #expect(opacity < 1)
                #expect(height() == first)
            }
            if frames == 18 {
                let mid = height()
                #expect(mid > 0 && mid < 30)
            }
        }
        #expect(earlyIdle.isEmpty)
        #expect(frames > 18 && frames < 400)
        #expect(height() == 0)
    }

    @Test(arguments: [false, true])
    func childExitSurvivesInPlaceResizeOrAnAdjacentArrival(stationary: Bool) throws {
        let rt = Runtime<Bool>(state: true, viewport: Vec2(280, 180), pixelScale: 1) { pending, _ in
            let content: El<Bool> = col().key("meta").wFull().h(stationary ? 30 : (pending ? 44 : 20))
                .childExit(.opacity)
                .children(pending ? [el().key("badge").size(40, 10).bg(.white)] : [])
            let rows: El<Bool> = col().key("rows").wFull().growth().virtualize(30)
                .child(el().key("earlier").wFull().h(320))
                .children(stationary ? [] : [el().key("working").size(40, 20)])
                .child(col().key("row").wFull().arrivesWhole().child(content))
                .children(stationary && !pending ? [el().key("reply").wFull().h(20).arrivesWhole()] : [])
            return col().wFull().hFull().scrollY(stickBottom: true).child(rows)
        }
        rt.motionNeedsCause = true
        rt.poll = { pending, t, tx in
            guard t >= 0.5, pending else { return false }
            pending = false
            tx.growVisibleTailWithInk("rows")
            return true
        }
        for i in 0..<60 { _ = rt.frame(at: Double(i) / 120) }
        let badge = try #require(rt.flatNodes.first { $0.key == "badge" }).nodeId
        let row = try #require(rt.flatNodes.first { $0.key == "row" })
        func order() -> [String] {
            rt.flatNodes.compactMap { n in
                guard let i = n.parentIndex, rt.flatNodes[i].key == "rows" else { return nil }
                return n.key
            }
        }
        let before = order()
        _ = rt.frame(at: 0.5)
        let g = try #require(rt.growthRows["growth:\(row.path)"]?.track)
        if stationary {
            #expect(abs(g.h - 30) < 1e-4 && !g.moving)
        } else {
            #expect(order() == before)
            #expect(g.target < 44)
        }
        let exiting = rt.scene.isExiting(badge)
        let fading = rt.scene.store.isAnimating(badge, Props.PRESENCE)
        #expect(exiting && fading)
        for i in 61...132 { _ = rt.frame(at: Double(i) / 120) }
        let retained = rt.scene.hasNode(badge)
        #expect(!retained)
    }

    @Test(arguments: [false, true])
    func shrinkingFoldFollowsIncomingRowThroughLaterCommits(laterCommit: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 180), pixelScale: 1) { stage, _ in
            let footer: El<Int> = col().key("footer").wFull().foldGlide(Spring(duration: 0.4, bounce: 0))
                .child(el().wFull().h(stage > 0 ? 10 : 30))
            let rows: El<Int> = col().key("rows").wFull().growth().virtualize(48)
                .child(el().key("earlier").wFull().h(320))
                .child(footer)
                .children(stage > 0 ? [el().key("arrival").wFull().h(64).arrivesWhole()] : [])
                .child(el().key("working").size(40, 20))
            return col().wFull().hFull()
                .child(col().key("viewport").wFull().grow(1).minH(0).scrollY(stickBottom: true).child(rows))
                .child(el().key("room").wFull().h(stage > 0 ? 0 : 40))
        }
        rt.motionNeedsCause = true
        rt.poll = { stage, t, tx in
            if stage == 0 && t >= 0.5 {
                stage = 1
                tx.growVisibleTailFrom("rows", row: "arrival", panel: "room")
                return true
            }
            if stage == 1 && t >= 0.55 && laterCommit {
                stage = 2
                return true
            }
            return false
        }
        var issues: [String] = []
        for i in 0..<90 {
            _ = rt.frame(at: Double(i) / 120)
            guard i >= 60 else { continue }
            let arrival = try #require(rt.flatNodes.first { $0.key == "arrival" })
            let footer = try #require(rt.flatNodes.first { $0.key == "footer" })
            let incoming = try #require(rt.growthRows["growth:\(arrival.path)"]?.track.h)
            let following = try #require(rt.growthRows["fold:\(footer.path)"]?.track.h)
            let expected = 10 + 20 * (1 - incoming / 64)
            if abs(following - expected) >= 1.0 / 32 {
                issues.append("step \(i), incoming \(incoming), footer \(following)")
            }
        }
        #expect(issues.isEmpty, "\(issues.prefix(3))")
        let stage = rt.state
        #expect(stage == (laterCommit ? 2 : 1))
    }

    @Test func openingDockDoesNotSnapArrivalOrDetachPin() throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(300, 220), pixelScale: 1) { open, _ in
            let rows: El<Bool> = col().key("rows").wFull().growth().virtualize(40)
                .child(el().key("earlier").wFull().h(320))
                .children(open ? [el().key("arrival").wFull().h(40).arrivesWhole()] : [])
                .child(el().key("working").size(40, 20))
            return col().wFull().hFull()
                .child(col().key("viewport").wFull().grow(1).minH(0).scrollY(stickBottom: true).child(rows))
                .child(el().key("dock").wFull().h(open ? 45 : 0))
        }
        rt.motionNeedsCause = true
        rt.poll = { open, t, tx in
            guard !open, t >= 0.5 else { return false }
            open = true
            tx.growVisibleTailWithInk("rows")
            return true
        }
        let run = MotionGateRun(rt, hz: 120)
        run.idle(0.45)
        for _ in 0..<18 where !rt.state { run.step() }
        let arrival = try #require(rt.flatNodes.first { $0.key == "arrival" })
        let first = try #require(rt.growthRows["growth:\(arrival.path)"]?.track.h)
        #expect(first > 0 && first < 40)
        run.play(1)
        let excursion = motionGateMetrics(run.rec).maxExcursionPt
        #expect(excursion <= 2)
        let pinned = rt.scrollAtBottom(forKey: "viewport")
        #expect(pinned == true)
    }

    @Test func timerMountPreservesExplicitTransitionAndSmoothFeather() throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(300, 180), pixelScale: 2) { mounted, _ in
            let key: (Bool, Int) -> String = { on, i in i == 0 ? "earlier" : (on && i == 1 ? "cmd" : "working") }
            let rows: El<Bool> = col().key("rows").wFull().growth()
                .virtualRows(count: mounted ? 3 : 2, estimatedRowHeight: 30, key: key) { s, i in
                    switch key(s, i) {
                    case "earlier": return el().wFull().h(260).bg(.white)
                    case "cmd":
                        return el().wFull().h(30).bg(.white)
                            .foldGlide(Spring(duration: 0.26, bounce: 0)).foldFeather(10)
                            .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    default: return el().wFull().h(24).bg(.white)
                    }
                }
            return col().wFull().hFull().scrollY(stickBottom: true).child(rows)
        }
        rt.motionNeedsCause = true
        rt.poll = { mounted, t, tx in
            if t == 0 { tx.wakeAfter(0.304) }
            guard t >= 0.304, !mounted else { return false }
            mounted = true
            tx.growVisibleTail("rows")
            return true
        }
        let run = MotionGateRun(rt, hz: 120)
        run.idle(0.25)
        for _ in 0..<18 where !rt.state { run.step() }
        let cmd = try #require(rt.flatNodes.first { $0.key == "cmd" })
        let op = try #require(rt.scene.presented(cmd.nodeId)).opacity
        #expect(op > 0 && op < 0.85)
        let feather = cmd.el.clipFade?.w ?? 0
        #expect(feather > 0)
        run.stepN(90)
        let final = try #require(rt.scene.presented(cmd.nodeId)).opacity
        #expect(abs(final - 1) < 1e-3)
    }
}
