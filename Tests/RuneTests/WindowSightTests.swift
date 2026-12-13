import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Covered window reveal checks")
struct WindowSightTests {
    @Test func aRealNotificationSupersedesOnlyTheSurfaceGuess() {
        var sight = WindowSight.seen
        sight = sight.step(.surface, on: true)
        #expect(sight.has(.surface))
        sight = sight.step(.system, on: true)
        #expect(!sight.has(.surface))
        sight = sight.step(.windows, on: true).step(.surface, on: true)
        #expect(sight.has(.surface) && sight.has(.windows) && sight.has(.system))
        sight = sight.step(.system, on: false)
        #expect(sight.isCovered && sight.has(.windows))
        #expect(!sight.has(.system) && !sight.has(.surface))
        #expect(sight.step(.windows, on: false) == .seen)
    }

    @Test func hideOrRevealSuppressesExpiredLookAndStaleResetsTheBackoff() {
        var life = WindowLife.shown(sight: .seen)
        var look = Win32WindowLook.due
        life.cover(.windows, on: true)
        look.found(seen: false, moving: true, at: 0)
        #expect(look.deadline(covered: life.isCovered) == 0.25)
        look.found(seen: false, moving: true, at: 0.25)
        #expect(look.deadline(covered: life.isCovered) == 0.75)
        life = .hidden(at: 1)
        #expect(look.deadline(covered: life.isCovered) == nil)
        let didShow = life.show()
        #expect(didShow)
        #expect(look.deadline(covered: life.isCovered) == nil)
        #expect(look.deadline(covered: WindowLife.finished.isCovered) == nil)
        look = .due
        look.found(seen: false, moving: true, at: 1)
        #expect(look.deadline == 1.25)
    }

    @Test func visibleLoopShowsButAClippedOrReducedLoopDoesNot() {
        func render(x: Float, reduced: Bool) -> Runtime<Void> {
            let rt = Runtime<Void>(state: (), viewport: Vec2(100, 80)) { _, _ in
                el().sizeFull().clip().child(
                    el().key("spinner").size(12, 12).absolute(x: x, y: 8).bg(.white)
                        .looping(.rotation(period: 1))
                )
            }
            rt.reducedMotion = reduced
            _ = rt.renderFrame(at: 0)
            return rt
        }
        #expect(render(x: 8, reduced: false).loopsShown)
        #expect(!render(x: 300, reduced: false).loopsShown)
        #expect(!render(x: 8, reduced: true).loopsShown)
    }

    @Test func shaderClocksAndPulsingCaretsKeepARecheckArmed() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(100, 80)) { _, _ in el().sizeFull() }
        _ = rt.renderFrame(at: 0)
        #expect(!rt.loopsShown)
        rt.paintShaderClocksActive = true
        #expect(rt.loopsShown)
        rt.paintShaderClocksActive = false
        let target = CaretFingerprint(node: NodeId(1), anchor: 3, focus: 3, upstream: false,
                                      textLen: 5, aroundHash: 11, extraHash: 0)
        rt.caretBlinkMachine.step(.pulse(target: target, period: 1, now: 0))
        #expect(rt.loopsShown)
        rt.caretBlinkMachine.step(.deactivate)
        #expect(!rt.loopsShown)
    }
}
