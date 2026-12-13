import RuneMotion
import Testing
@testable import Rune

@Suite
struct ModalHitGridTests {
    private struct State {
        var overflow = false
        var cover = false
    }

    private func layered(_ state: State) -> El<State> {
        var host: El<State> = el().key("host").size(360, 240)
        for i in 0..<300 {
            let x = Float(i % 30) * 10, y = Float(i / 30) * 20
            host = host.child(el().key("child-\(i)").size(8, 14).absolute(x: x, y: y).hit())
        }
        if state.overflow {
            host = host.child(el().key("tail").absolute(x: 385, y: 10).size(90, 40).hit())
        }

        let modal: El<State> = el().key("modal").absolute(x: 50, y: 50).size(100, 100).modal().modalScope("host")
            .child(el().key("trigger").size(45, 25).onClick { _ in })
            .child(el().key("control").size(48, 36).absolute(x: 190, y: 15).onClick { _ in })
        var out: El<State> = el().size(540, 260).child(host).child(modal)
        if state.cover {
            out = out.child(el().key("overlay").size(140, 60).absolute(x: 305, y: 10).raise().onClick { _ in })
        }
        return out
    }

    @Test(arguments: [false, true])
    func repeatMissesUseThePublishedOverflow(_ native: Bool) throws {
        let rt = Runtime(state: State(), viewport: Vec2(540, 260)) { state, _ in layered(state) }
        func draw(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        draw(0)
        let modal = try #require(rt.flatNodes.firstIndex(where: { $0.el.keyId == "modal" }))
        let before = rt.pickCandidates.modalRebuilds
        for _ in 0..<50 {
            #expect(rt.blockingModal(at: Vec2(205, 57)) == modal)
            #expect(rt.blockingModal(at: Vec2(90, 90)) == nil)
            #expect(rt.blockingModal(at: Vec2(250, 80)) == nil)
            #expect(rt.blockingModal(at: Vec2(400, 36)) == nil)
        }
        #expect(rt.pickCandidates.modalRebuilds - before <= 2)
        #expect(rt.pickCandidates.modalRebuilds >= 2)

        rt.state.overflow = true
        rt.invalidate(at: 1)
        draw(1)
        #expect(rt.blockingModal(at: Vec2(400, 36)) != nil)
        #expect(rt.blockingModal(at: Vec2(340, 36)) != nil)
        rt.state.cover = true
        rt.invalidate(at: 2)
        draw(2)
        // A raised control takes input from the first sample of its
        // entrance, including outside the host's bounds.
        #expect(rt.blockingModal(at: Vec2(450, 36)) != nil)
        let overlay = try #require(rt.flatNodes.first(where: { $0.el.keyId == "overlay" }))
        #expect(rt.hitGeometryByPath[overlay.path]?.opacity == 0)
        #expect(rt.blockingModal(at: Vec2(400, 36)) == nil)
        #expect(rt.blockingModal(at: Vec2(340, 36)) == nil)
        let commit = rt.commitCount
        draw(2 + 1.0 / 60)
        #expect(rt.commitCount == commit)
        #expect((rt.hitGeometryByPath[overlay.path]?.opacity ?? 0) > 0.001)
        #expect(rt.blockingModal(at: Vec2(400, 36)) == nil)
        #expect(rt.blockingModal(at: Vec2(340, 36)) == nil)
        #expect(rt.blockingModal(at: Vec2(450, 36)) != nil)
    }

    @Test(arguments: [false, true])
    func rotatedAndSlantedCornerMissesDoNotFallBackToTheEnclosingBox(_ native: Bool) throws {
        for slanted in [false, true] {
            let rt = Runtime(state: 0, viewport: Vec2(300, 300)) { _, _ in
                var sheet: El<Int> = el().key("sheet").absolute(x: 100, y: 100).size(100, 100).modal()
                sheet = slanted ? sheet.slant(0.35) : sheet.rotate(.pi / 4)
                return el().size(300, 300).child(sheet)
            }
            if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
            let path = try #require(rt.activeModalPath)
            let modal = try #require(rt.currentNodeIndex(path))
            #expect(rt.blockingModal(at: Vec2(102, 102)) == modal)
            #expect(rt.blockingModal(at: Vec2(150, 150)) == nil)
            if !slanted {
                #expect(rt.blockingModal(at: Vec2(150, 90)) == nil)
                #expect(rt.blockingModal(at: Vec2(150, 70)) == modal)
            }
        }
    }

    @Test(arguments: [false, true])
    func clipsHoldDuringFadeButTransparentAncestorsDoNot(_ native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(320, 240)) { transparent, _ in
            el().size(320, 240)
                .child(el().size(160, 200).clip().opacity(transparent ? 0 : 1)
                    .child(el().key("sheet").size(130, 90).absolute(x: 110, y: 50).modal()))
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        let path = try #require(rt.activeModalPath)
        let sheet = try #require(rt.currentNodeIndex(path))
        rt.hitGeometryByPath[path]?.opacity = 0
        #expect(rt.blockingModal(at: Vec2(135, 80)) == nil)
        #expect(rt.blockingModal(at: Vec2(164, 80)) == sheet)
        rt.state = true
        rt.invalidate(at: 1)
        if native { _ = rt.renderFrame(at: 1) } else { _ = rt.frame(at: 1) }
        #expect(rt.blockingModal(at: Vec2(135, 80)) != nil)
    }
}
