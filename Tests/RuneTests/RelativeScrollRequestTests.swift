import Testing
@testable import Rune

@Suite("Relative viewport requests")
struct RelativeScrollRequestTests {
    private func board() -> Runtime<Void> {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 200)) { _, _ in
            col().key("board").size(200, 160).scrollXY().child(el().size(800, 720).minW(800).minH(720))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func relativeRequestsUseTheLatestTargetAndClampEachStep() {
        let rt = board()
        rt.update { _, tx in
            tx.scrollToInstantF64("board", x: 140, y: 90)
            tx.scrollByF64("board", dx: 40.5, dy: nil)
            tx.scrollByF64("board", dx: nil, dy: -210)
            tx.scrollByF64("board", dx: .nan, dy: 80)
            tx.scrollByF64("board", dx: -0.25, dy: .infinity)
        }
        _ = rt.frame(at: 0.016)
        #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(180.25, 80))
    }

    @Test func relativeStepsRetargetARunningGlideAndLeaveTheOtherLaneMoving() {
        let rt = board()
        rt.update { _, tx in tx.scrollToGlide("board", x: 220, y: 180) }
        _ = rt.frame(at: 0.01)
        rt.update { _, tx in tx.scrollByF64("board", dx: 40, dy: nil) }
        _ = rt.frame(at: 0.02)
        #expect(rt.scrollOffsetF64(forKey: "board")?.x == 260)
        for tick in 3...122 { _ = rt.frame(at: Double(tick) / 60) }
        #expect(rt.scrollOffsetF64(forKey: "board") == SIMD2(260, 180))
    }
}
