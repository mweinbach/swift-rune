import Testing
import Rune
@testable import RuneIndependentPresent

@Suite("Independent presentation example")
struct IndependentPresentTests {
    typealias Demo = IndependentPresent

    @Test func inlineStallTracksBothCardsAndClampsTheList() throws {
        let frames = try Demo.inlineFrames()
        #expect(frames.count == 6)
        let last = try #require(frames.last)
        let back = try #require(last.layer(1))
        let front = try #require(last.layer(2))
        #expect(back.translation.x > 0)
        #expect(front.translation.x == -back.translation.x)
        #expect(front.opacity == 0.75)
        #expect(last.layer(3)?.scrollOffset.y == 1_000)
        for frame in frames {
            let list = try #require(frame.layer(3))
            #expect((1_000...1_400).contains(list.scrollOffset.y))
        }
    }

    @Test func liveControlsAndPopoverDeliverPresses() throws {
        let runtime = Runtime(state: Demo.State(), viewport: Vec2(680, 590), pixelScale: 2,
                              systemDark: true, view: Demo.view)
        runtime.frame(at: 0)
        #expect(runtime.elements().count { $0.key?.hasPrefix("row_") == true } == 18)
        try runtime.tryClick("btn_mode")
        try runtime.tryClick("btn_fade")
        try runtime.tryClick("btn_swap")
        try runtime.tryClick("btn_pop")
        try runtime.tryClick("popover_overlay")
        #expect(!runtime.state.threaded)
        #expect(!runtime.state.faded)
        #expect(runtime.state.swapped)
        #expect(runtime.state.popoverHits == 1)
        #expect(runtime.state.frontHits == 0 && runtime.state.backHits == 0)
        #expect(runtime.state.stageHits == 0)
        try runtime.tryClick("btn_blur")
        #expect(runtime.state.fallbackBlur)
        try runtime.tryClick("btn_fling_down")
        #expect(runtime.state.impulseSeq == 1)
        #expect(runtime.state.impulseVelocity.y == 1_800)
        try runtime.tryClick("btn_fling_up")
        #expect(runtime.state.impulseSeq == 2)
        #expect(runtime.state.impulseVelocity.y == -1_800)
    }
}
