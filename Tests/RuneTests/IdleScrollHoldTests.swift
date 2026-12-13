import Testing
@testable import Rune

@Suite("Idle scroll deadline handling")
struct IdleScrollHoldTests {
    @Test(arguments: [false, true])
    func expiresWhileThereIsNoHoverTarget(_ native: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            col().key("plane").sizeFull().scrollXY()
                .child(el().size(600, 800).bg(.white))
        }
        func step(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) }
            else { _ = rt.frame(at: time) }
        }
        step(0)
        let path = try #require(rt.flatNodes.first { $0.key == "plane" }?.path)
        rt.update(at: 0) { _, tx in tx.scrollToInstant("plane", x: 100, y: 0) }
        step(1.0 / 120)
        let due = try #require(rt.scrollNudges[path]?.due())
        step(due - 0.001)
        #expect(rt.scrollNudges[path] != nil)
        step(due + 0.001)
        #expect(rt.scrollNudges[path] == nil && rt.scrollHoldWake == nil)
    }
}
