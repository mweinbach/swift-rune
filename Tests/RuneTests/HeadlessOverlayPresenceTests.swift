import Testing
@testable import Rune

struct HeadlessOverlayPresenceTests {
    @Test func fadeSpansTwelveFramesAtSixtyHertz() {
        var overlay = HeadlessOverlayPresence.hidden
        #expect(!overlay.acceptsInput)
        #expect(overlay.step(.show(0.2), at: 0) == [.revealed])
        #expect(overlay.acceptsInput)
        for i in 0..<12 {
            let now = Double(i) / 60
            #expect(overlay.step(.tick, at: now) == [])
            #expect(overlay.fading && overlay.drawing)
            #expect(abs(overlay.alpha(at: now) - Float(i) / 12) < 1e-5)
        }
        #expect(overlay.step(.tick, at: 0.2) == [])
        #expect(overlay == .shown)
        #expect(overlay.step(.hide(0.2), at: 0.2) == [.inputStopped])
        #expect(!overlay.acceptsInput)
        #expect(overlay.drawing)
        #expect(abs(overlay.alpha(at: 0.3) - 0.5) < 1e-6)
        #expect(overlay.step(.tick, at: 0.4) == [.hidden])
        #expect(!overlay.drawing)
        #expect(overlay.step(.tick, at: 0.5) == [])
    }

    @Test func reversalStartsAtTheCurrentOpacityAndCancelsThePreviousCompletion() {
        var p = HeadlessOverlayPresence.shown
        #expect(p.step(.hide(0.2), at: 5) == [.inputStopped])
        #expect(p.step(.show(0.3), at: 5.05) == [.revealed])
        #expect(abs(p.alpha(at: 5.05) - 0.75) < 1e-6)
        #expect(p.step(.tick, at: 5.2).isEmpty)
        #expect(abs(p.alpha(at: 5.2) - 0.875) < 1e-6)
        #expect(p.step(.tick, at: 5.35).isEmpty)
        #expect(p == .shown)
        #expect(p.step(.show(0.8), at: 5.4).isEmpty)
        #expect(p.step(.hide(.infinity), at: 6) == [.inputStopped, .hidden])
        #expect(p.step(.hide(0), at: 7).isEmpty)
        #expect(p.step(.show(.nan), at: 8) == [.revealed])
        #expect(p == .shown)
    }
}
