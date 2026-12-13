import Testing
import RuneMotion
@testable import Rune

@Suite
struct GlideRevealTests {
    @Test func estimatesAreBoundedAndSettleFromExactGeometry() {
        var glide = GlideReveal(id: .hash("feed"), estimatedEnd: 3100)
        glide.clampEstimate(maximum: 2000)
        #expect(glide.phase == .approaching(estimatedEnd: 2000))
        let early = glide.tick(offset: 1650, viewport: 200, gliding: true)
        #expect(!early)
        let ready = glide.tick(offset: 1820, viewport: 200, gliding: true)
        #expect(ready)
        #expect(glide.phase == .settlingExact)
        let retarget = glide.refine(mounted: true, target: 2150, current: 1820,
                                    aim: 2000, viewport: 200, gliding: true)
        #expect(retarget == .retarget(2150))
        let same = glide.refine(mounted: true, target: 2150.2, current: 1930,
                                aim: 2150, viewport: 200, gliding: true)
        #expect(same == nil)
        #expect(glide.passesLeft == 7)
        let approach = glide.refine(mounted: false, target: 3000, current: 2150,
                                    aim: nil, viewport: 200, gliding: false)
        #expect(approach == .retarget(3000))
        #expect(glide.phase == .approaching(estimatedEnd: 3000))
        _ = glide.tick(offset: 3000, viewport: 200, gliding: false)
        for _ in 0..<6 {
            let step = glide.refine(mounted: false, target: 3000, current: 3000, aim: nil,
                                    viewport: 200, gliding: false)
            #expect(step == .mountAndRefine)
        }
        let stop = glide.refine(mounted: false, target: 3000, current: 3000, aim: nil,
                                viewport: 200, gliding: false)
        #expect(stop == .settled)
    }

    private func list(sticky: Bool = false) -> Runtime<Int> {
        let rt = Runtime<Int>(state: 120, viewport: Vec2(300, 200)) { count, _ in
            let items: El<Int> = col().key("rows").wFull().virtualOverscan(0.5, 0.25)
                .virtualRows(count: count, estimatedRowHeight: 30, key: { _, i in "r\(i)" }) { _, i in
                    el().wFull().h(i.isMultiple(of: 2) ? 44 : 52).child(text("row \(i)"))
                }
            return col().size(300, 200).child(
                col().key("vp").size(300, 200).scrollY(stickBottom: sticky).child(items))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func settle(_ rt: Runtime<Int>, from time: Double) -> Double {
        var t = time
        for _ in 0..<360 {
            t += 1.0 / 60
            _ = rt.frame(at: t)
            if !rt.isAnimating && !rt.hasPendingCommit { break }
        }
        return t
    }

    @Test func visibleDestinationStaysIdleThenLongJumpRefines() throws {
        let rt = list()
        let commits = rt.commitCount
        rt.updateIf { _, tx in tx.scrollCenterUnlessVisibleIn("vp", "r1"); return false }
        _ = rt.frame(at: 1.0 / 60)
        #expect(rt.commitCount == commits)
        #expect(rt.scrollOffset(forKey: "vp").y == 0)
        rt.updateIf { _, tx in tx.scrollCenterIn("vp", "r90"); return false }
        _ = rt.frame(at: 2.0 / 60)
        #expect(rt.isAnimating)
        #expect(rt.commitCount - commits <= 1)
        let phase = try #require(rt.scrollRequestsState.activeGlide?.glide?.phase)
        if case .approaching = phase {} else { Issue.record("Expected an estimated approach") }
        #expect(rt.element(byKey: "r90") == nil)
        _ = settle(rt, from: 2.0 / 60)
        #expect(rt.scrollRequestsState.activeGlide == nil)
        let row = try #require(rt.element(byKey: "r90"))
        let mid = row.rect[1] + row.rect[3] / 2
        #expect(abs(mid - 100) < 1.5)
    }

    @Test func appendingAndRevealingApproachesAnUnmeasuredDestination() throws {
        let rt = list()
        rt.update { count, tx in
            count += 40
            tx.scrollCenterIn("vp", "r138")
        }
        _ = rt.frame(at: 1.0 / 60)
        let phase = try #require(rt.scrollRequestsState.activeGlide?.glide?.phase)
        if case .approaching = phase {} else { Issue.record("Expected a glide from the estimated launch point") }
        let first = rt.scrollOffset(forKey: "vp").y
        _ = rt.frame(at: 2.0 / 60)
        #expect(rt.scrollOffset(forKey: "vp").y > first)
        _ = settle(rt, from: 2.0 / 60)
        #expect(rt.scrollRequestsState.activeGlide == nil)
        let row = try #require(rt.element(byKey: "r138"))
        #expect(abs(row.rect[1] + row.rect[3] / 2 - 100) < 1.5)
    }

    @Test(arguments: [false, true])
    func immediateOrReducedRevealUsesMeasuredDestination(reduced: Bool) throws {
        let rt = list()
        rt.setSystemReducedMotion(reduced)
        rt.update { count, tx in
            count += 40
            if !reduced { tx.instant() }
            tx.scrollCenterIn("vp", "r138")
        }
        _ = rt.frame(at: 1.0 / 60)
        #expect(rt.scrollRequestsState.activeGlide == nil)
        let row = try #require(rt.element(byKey: "r138"))
        #expect(abs(row.rect[1] + row.rect[3] / 2 - 100) < 1.5)
    }

    @Test func settlingRevealsTheNewlyMountedHorizontalViewport() throws {
        let rt = Runtime<Int>(state: 100, viewport: Vec2(300, 200)) { count, _ in
            let items: El<Int> = col().key("rows").wFull()
                .virtualRows(count: count, estimatedRowHeight: 50, key: { _, i in "r\(i)" }) { _, i in
                    guard i == 89 else { return el().wFull().h(50) }
                    let tiles: El<Int> = row().child(el().size(550, 50)).child(el().key("hit").size(50, 50))
                    return col().wFull().h(50).scrollX().child(tiles)
                }
            return col().size(300, 200).child(col().key("vp").size(300, 200).scrollY(stickBottom: false).child(items))
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.scrollCenterIn("vp", "r89/hit") }
        _ = settle(rt, from: 0)
        let hit = try #require(rt.element(byKey: "hit"))
        #expect(abs(hit.rect[0] - 250) < 1)
        #expect(abs(hit.rect[1] - 75) < 1)
    }

    @Test func wheelCancelsOnlyTheDestinationViewport() {
        let rt = list()
        rt.updateIf { _, tx in tx.scrollCenterIn("vp", "r90"); return false }
        _ = rt.frame(at: 1.0 / 60)
        let before = rt.scrollOffset(forKey: "vp").y
        #expect(rt.scrollRequestsState.activeGlide != nil)
        rt.scrollRequestsState.cancelGlide(viewport: "other")
        #expect(rt.scrollRequestsState.activeGlide != nil)
        rt.wheelXY(150, 100, 0, 120, now: 0.02)
        _ = settle(rt, from: 0.02)
        #expect(rt.scrollRequestsState.activeGlide == nil)
        #expect(rt.scrollOffset(forKey: "vp").y < before)
    }

    @Test func releaseStaysDetachedEvenWhenTheTargetClampsToTheEnd() throws {
        let rt = list(sticky: true)
        rt.updateIf { _, tx in tx.instant(); tx.scrollToY("vp", 0); return false }
        _ = rt.frame(at: 1.0 / 60)
        rt.updateIf { _, tx in
            tx.releaseStickBottom("vp")
            tx.scrollCenterIn("vp", "r119")
            return false
        }
        _ = rt.frame(at: 2.0 / 60)
        let request = try #require(rt.scrollRequestsState.activeGlide)
        #expect(request.detached && !request.atEnd)
        rt.scrollRequestsState.stepNewTail(viewport: request.viewport, key: "r120")
        #expect(rt.scrollRequestsState.activeGlide?.key == "r119")
        let time = settle(rt, from: 2.0 / 60)
        let y = rt.scrollOffset(forKey: "vp").y
        #expect(rt.scrollAtBottom(forKey: "vp") == true)
        #expect(rt.scrollPinned(forKey: "vp") == false)
        rt.update { count, tx in count += 8; tx.instant() }
        _ = rt.frame(at: time + 0.02)
        #expect(abs(rt.scrollOffset(forKey: "vp").y - y) < 1.5)
    }

    @Test(arguments: [true, false])
    func grossEstimationErrorsStillLandOnTheMeasuredRow(under: Bool) throws {
        let estimate: Float = under ? 16 : 120
        let actual: Float = under ? 64 : 24
        let rt = Runtime<Int>(state: 80, viewport: Vec2(300, 200)) { count, _ in
            let rows: El<Int> = col().key("rows").wFull().virtualOverscan(0.5, 0.25)
                .virtualRows(count: count, estimatedRowHeight: estimate, key: { _, i in "r\(i)" }) { _, i in
                    el().wFull().h(actual).child(text("row \(i)"))
                }
            return col().size(300, 200).child(
                col().key("vp").size(300, 200).scrollY().child(rows))
        }
        _ = rt.frame(at: 0)
        let commits = rt.commitCount
        rt.updateIf { _, tx in tx.scrollCenterIn("vp", "r60"); return false }
        _ = rt.frame(at: 1.0 / 60)
        #expect(rt.commitCount - commits <= 1)
        _ = settle(rt, from: 1.0 / 60)
        #expect(rt.scrollRequestsState.activeGlide == nil)
        let target = try #require(rt.element(byKey: "r60"))
        #expect(abs(target.rect[1] + target.rect[3] / 2 - 100) < 1.5)
    }

    @Test func appendingDuringApproachFollowsNewTailAndRepinsOnLanding() throws {
        let rt = list(sticky: true)
        rt.updateIf { _, tx in tx.instant(); tx.scrollToY("vp", 0); return false }
        _ = rt.frame(at: 1.0 / 60)
        #expect(rt.scrollPinned(forKey: "vp") == false)
        rt.updateIf { _, tx in tx.scrollCenterIn("vp", "r119"); return false }
        _ = rt.frame(at: 2.0 / 60)
        let request = try #require(rt.scrollRequestsState.activeGlide)
        guard case .approaching = request.glide?.phase else {
            Issue.record("Expected a long-distance approach")
            return
        }
        #expect(rt.scrollPinned(forKey: "vp") == false)
        rt.update { count, _ in count += 1 }
        rt.scrollRequestsState.stepNewTail(viewport: request.viewport, key: "r120")
        #expect(rt.scrollRequestsState.activeGlide?.key == "r120")
        _ = settle(rt, from: 2.0 / 60)
        #expect(rt.scrollRequestsState.activeGlide == nil)
        #expect(rt.scrollPinned(forKey: "vp") == true)
        #expect(rt.element(byKey: "r120") != nil)
    }

    @Test func unrelatedWheelPreservesGlideAndTouchCancelsExactSettling() throws {
        let rt = Runtime<Int>(state: 120, viewport: Vec2(300, 200)) { count, _ in
            func pane(_ key: String) -> El<Int> {
                let items: El<Int> = col().key("rows").wFull().virtualOverscan(0.5, 0.25)
                    .virtualRows(count: count, estimatedRowHeight: 30, key: { _, i in "r\(i)" }) { _, i in
                        el().wFull().h(i.isMultiple(of: 2) ? 44 : 52).child(text("\(key) \(i)"))
                    }
                return col().key(key).size(150, 200).scrollY().child(items)
            }
            return row().size(300, 200).child(pane("left")).child(pane("right"))
        }
        func begin() {
            rt.updateIf { _, tx in tx.scrollCenterIn("left", "r90"); return false }
            _ = rt.frame(at: rt.currentTime + 1.0 / 60)
        }
        _ = rt.frame(at: 0)
        begin()
        #expect(rt.scrollRequestsState.activeGlide != nil)
        rt.wheelXY(225, 100, 0, -80, now: rt.currentTime)
        #expect(rt.scrollRequestsState.activeGlide != nil)
        _ = settle(rt, from: rt.currentTime)
        #expect(rt.scrollOffset(forKey: "right").y > 0)
        #expect(rt.scrollRequestsState.activeGlide == nil)
        let target = try #require(rt.element(byKey: "r90"))
        #expect(abs(target.rect[1] + target.rect[3] / 2 - 100) < 1.5)

        rt.updateIf { _, tx in tx.instant(); tx.scrollToY("left", 0); return false }
        _ = rt.frame(at: rt.currentTime + 1.0 / 60)
        begin()
        for _ in 0..<120 {
            if rt.scrollRequestsState.activeGlide?.glide?.phase == .settlingExact { break }
            _ = rt.frame(at: rt.currentTime + 1.0 / 60)
        }
        let request = try #require(rt.scrollRequestsState.activeGlide)
        #expect(request.glide?.phase == .settlingExact)
        let now = rt.currentTime
        rt.touchDown(id: 1, at: Vec2(75, 100), time: now)
        rt.touchMove(id: 1, at: Vec2(75, 160), time: now + 0.05)
        rt.touchUp(id: 1, at: Vec2(75, 160), time: now + 0.3)
        _ = rt.frame(at: now + 0.31)
        #expect(rt.scrollRequestsState.activeGlide == nil)
        #expect(!rt.scrollRequestsState.reveals.contains { $0.viewport == request.viewport })
        let offset = rt.scrollOffset(forKey: "left").y
        _ = settle(rt, from: rt.currentTime)
        #expect(abs(rt.scrollOffset(forKey: "left").y - offset) < 2)
    }
}
