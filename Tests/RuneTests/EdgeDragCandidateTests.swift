import Testing
@testable import Rune

@Suite("Window edge drag arbitration")
struct EdgeDragCandidateTests {
    private struct Model {
        var log: [Drag] = []
        var owners: [String] = []
        var showLeft = true
        var presses = 0
    }

    private func rig() -> Runtime<Model> {
        let runtime = Runtime(state: Model(), viewport: Vec2(300, 300)) { s, _ -> El<Model> in
            func remember(_ owner: String) -> (inout Model, inout Drag, inout Tx) -> Void {
                { s, drag, tx in
                    if drag.phase == .down { drag.data = 78 }
                    if drag.phase == .up { s.owners.append(owner) }
                    s.log.append(drag)
                    tx.liveOnly()
                }
            }
            var child: El<Model> = col().key("list").size(300, 300).scroll()
                .child(el().size(300, 700).onPress { $0.presses += 1 })
            if s.showLeft { child = child.onEdgeDrag(.left, width: 20, remember("inner")) }
            return col().key("outer").size(300, 300).dir(.rtl)
                .onEdgeDrag(.left, width: 20, remember("outer"))
                .onEdgeDrag(.right, width: 20, remember("outer"))
                .onEdgeDrag(.top, width: 20, remember("outer"))
                .onEdgeDrag(.bottom, width: 20, remember("outer"))
                .child(child)
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test func firstMotionChoosesPhysicalEdgeAndInnermostHandlerPerSide() {
        let rt = rig()
        let cases: [(Vec2, Vec2, SwipeEdge)] = [
            (Vec2(5, 5), Vec2(80, 5), .left), (Vec2(5, 5), Vec2(5, 80), .top),
            (Vec2(295, 150), Vec2(220, 150), .right), (Vec2(150, 295), Vec2(150, 220), .bottom)
        ]
        for (i, entry) in cases.enumerated() {
            let (origin, end, edge) = entry
            let t = Double(i) + 0.1
            rt.touch(id: 1, phase: .started, at: origin, time: t)
            let small = Vec2(origin.x + (end.x - origin.x) / 10, origin.y + (end.y - origin.y) / 10)
            rt.touch(id: 1, phase: .moved, at: small, time: t + 0.01)
            #expect(rt.state.log.count == i * 3)
            rt.touch(id: 1, phase: .moved, at: end, time: t + 0.02)
            rt.touch(id: 1, phase: .ended, at: end, time: t + 0.03)
            _ = rt.frame(at: t + 0.04)
            let events = rt.state.log.suffix(3)
            #expect(events.map(\.phase) == [.down, .move, .up])
            #expect(events.allSatisfy { $0.touch && $0.direction == .rtl && $0.edge == edge && !$0.cancelled() })
            #expect(events.last?.data == 78)
        }
        #expect(rt.state.owners == ["inner", "outer", "outer", "outer"])
        #expect(rt.scrollOffset(forKey: "list") == .zero)
        #expect(rt.state.presses == 0)
    }

    @Test func exactDiagonalIsUnclaimedAndSafeAreaExcludesKeyboard() {
        let rt = rig()
        rt.touch(id: 1, phase: .started, at: Vec2(5, 5), time: 0.01)
        rt.touch(id: 1, phase: .moved, at: Vec2(30, 30), time: 0.02)
        rt.touch(id: 1, phase: .ended, at: Vec2(30, 30), time: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.log.isEmpty)
        #expect(rt.edgeDragCandidates(at: Vec2(32, 210)).isEmpty)
        rt.setSafeArea(top: 12, right: 8, bottom: 4, left: 12)
        rt.setKeyboardInset(110)
        _ = rt.frame(at: 0.05)
        #expect(rt.edgeDragCandidates(at: Vec2(32, 210))[.left] != nil)
        #expect(rt.edgeDragCandidates(at: Vec2(100, 210))[.bottom] == nil)
        #expect(rt.edgeDragCandidates(at: Vec2(100, 276))[.bottom] != nil)
    }

    @Test func pressedCornerRetainsOtherCandidatesAcrossCommit() {
        let rt = rig()
        rt.touch(id: 1, phase: .started, at: Vec2(5, 5), time: 0.01)
        rt.update { s, tx in s.showLeft = false; tx.instant() }
        _ = rt.frame(at: 0.02)
        rt.touch(id: 1, phase: .moved, at: Vec2(5, 80), time: 0.03)
        rt.touch(id: 1, phase: .ended, at: Vec2(5, 80), time: 0.04)
        #expect(rt.state.owners == ["outer"])
        #expect(rt.state.log.last?.edge == .top)
    }

    @Test func insetAndOccludedBandsAreNotWindowEdges() {
        let rt = Runtime(state: false, viewport: Vec2(300, 300)) { raised, _ -> El<Bool> in
            let inset: El<Bool> = el().key("inset").absolute(x: 80, y: 0).size(180, 200)
                .onEdgeDrag(.left, width: 20) { _, _, _ in }
                .onEdgeDrag(.top, width: 20) { _, _, _ in }
            var root: El<Bool> = el().size(300, 300).child(inset)
            if raised {
                root = root.child(el().absolute(x: 0, y: 0).size(300, 300).hit().wheelPassesBelow().raise())
            }
            return root
        }
        _ = rt.frame(at: 0)
        #expect(rt.edgeDragCandidates(at: Vec2(83, 60)).isEmpty)
        #expect(rt.edgeDragCandidates(at: Vec2(83, 5))[.top] != nil)
        rt.update { raised, tx in raised = true; tx.instant() }
        _ = rt.frame(at: 0.1)
        #expect(rt.edgeDragCandidates(at: Vec2(83, 5)).isEmpty)
    }
}
