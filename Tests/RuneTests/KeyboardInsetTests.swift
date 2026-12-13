// crates/rune/src/runtime/cx/keyboard_inset_tests.rs
import Testing
@testable import Rune

@Suite("Software keyboard timing and touch dismissal")
struct KeyboardInsetTests {
    @Test func keyboardCurvesAreMonotoneAndSafeForMalformedValues() {
        let expected: [KeyboardCurve] = [.easeInOut, .easeIn, .easeOut, .linear, .iosKeyboard]
        #expect([0, 1, 2, 3, 7].map(KeyboardCurve.fromUIKitRaw) == expected)
        #expect(KeyboardCurve.fromUIKitRaw(-1) == .iosKeyboard)
        #expect(KeyboardCurve.fromUIKitRaw(999) == .iosKeyboard)
        for curve in expected {
            #expect(curve.eval(-1) == 0 && curve.eval(0) == 0)
            #expect(curve.eval(1) == 1 && curve.eval(2) == 1)
            #expect(curve.eval(.nan) == 1 && curve.eval(.infinity) == 1)
            var previous: Float = 0
            for i in 0...1_000 {
                let next = curve.eval(Float(i) / 1_000)
                #expect(next >= previous && next <= 1)
                previous = next
            }
        }
        #expect(KeyboardCurve.iosKeyboard.eval(0.5) > 0.5)
    }

    @Test func trackerRejectsNonfiniteInputsAndClampsHostDuration() {
        var tracker = KeyboardInsetTracker()
        let emptyDrag = !tracker.beginInteractive(y: 12, time: 0)
        #expect(emptyDrag)
        let infiniteInset = !tracker.setImmediate(.infinity)
        #expect(infiniteInset)
        let negativeInset = !tracker.setImmediate(-12)
        #expect(negativeInset)
        let immediate = tracker.animate(to: 100, duration: .infinity, curve: .linear, reduced: false)
        #expect(immediate)
        #expect(tracker.current == 100 && !tracker.animating)
        let started = tracker.animate(to: 200, duration: 20, curve: .linear, reduced: false)
        #expect(started)
        let duplicate = !tracker.animate(to: 200, duration: 20, curve: .linear, reduced: false)
        #expect(duplicate)
        let emptyStep = !tracker.step(.nan, reduced: false).changed
        #expect(emptyStep)
        let middle = tracker.step(2.5, reduced: false).changed
        #expect(middle)
        #expect(tracker.current == 150)
        let landed = tracker.step(2.5, reduced: false).landedPositive
        #expect(landed)
        #expect(tracker.current == 200 && !tracker.animating)
        let prepared = tracker.beginInteractive(y: 200, time: 0)
        #expect(prepared)
        let invalidPosition = !tracker.updateInteractive(y: .nan, time: 0, viewHeight: 400, zoom: 2)
        #expect(invalidPosition)
        let above = !tracker.updateInteractive(y: 290, time: 0.1, viewHeight: 400, zoom: 2)
        #expect(above)
        let below = tracker.updateInteractive(y: 310, time: 0.2, viewHeight: 400, zoom: 2)
        #expect(below)
        #expect(tracker.engaged && tracker.current == 180)
        let result = tracker.endInteractive(cancelled: true, reduced: true) == .restored
        #expect(result)
        #expect(!tracker.interactive && tracker.current == 200)
    }

    @Test func animatedInsetsDriveViewAndViewportWithExactEndpoints() {
        var samples: [(Float, Float, Float)] = []
        let rt = Runtime(state: 0, viewport: Vec2(393, 852), pixelScale: 3) { _, cx in
            let h = cx.keyboardInset()
            samples.append((h, cx.keyboardInsetTarget(), cx.visibleViewport().w))
            return col().sizeFull().child(el().key("composer").size(393, 48).absolute(x: 0, y: max(0, 804 - h)))
        }
        _ = rt.frame(at: 0)
        #expect(!rt.isAnimating && rt.keyboardInsetRead())
        for _ in 0..<2 { rt.animateKeyboardInset(312, duration: 0.25, curve: .iosKeyboard) }
        _ = rt.frame(at: 0)
        #expect(rt.keyboardInset() == 0 && rt.keyboardInsetTarget() == 312 && rt.isAnimating)
        var previous: Float = 0
        for i in 1...14 {
            _ = rt.frame(at: Double(i) / 60)
            let current = rt.keyboardInset()
            #expect(current >= previous && rt.isAnimating)
            if i == 7 { #expect(current > 160 && current < 312) }
            previous = current
        }
        _ = rt.frame(at: 0.30)
        #expect(!rt.isAnimating && rt.keyboardInset() == 312)
        #expect(rt.presented("composer")?.rect == [0, 492, 393, 48])
        #expect(samples.last?.0 == 312 && samples.last?.1 == 312 && samples.last?.2 == 540)
        #expect(samples.dropFirst().allSatisfy { abs(852 - $0.0 - $0.2) < 0.01 })
    }

    @Test func reversingInFlightUsesPresentationAndReducedMotionSnaps() {
        let rt = Runtime(state: 0, viewport: Vec2(393, 852)) { _, _ in el() }
        _ = rt.frame(at: 0)
        rt.setKeyboardInsetAnimated(300, duration: 1, curve: .linear)
        _ = rt.frame(at: 0.4)
        let first = rt.keyboardInset()
        #expect(abs(first - 120) < 0.001)
        rt.animateKeyboardInset(0, duration: 0.2, curve: .linear)
        _ = rt.frame(at: 0.4)
        #expect(rt.keyboardInset() == first && rt.keyboardInsetTarget() == 0)
        _ = rt.frame(at: 0.5)
        #expect(abs(rt.keyboardInset() - 60) < 0.01)
        rt.setSystemReducedMotion(true)
        _ = rt.frame(at: 0.51)
        #expect(!rt.keyboardInsetAnimating() && rt.keyboardInset() == 0)
        rt.animateKeyboardInset(200, duration: 1, curve: .linear)
        #expect(rt.keyboardInset() == 200 && !rt.keyboardInsetAnimating())
        rt.setKeyboardInset(.nan)
        #expect(rt.keyboardInset() == 0 && rt.keyboardInsetTarget() == 0)
    }

    private struct Chat {
        var draft = TextEdit("hello")
    }

    private func chat(_ mode: KeyboardDismissMode, rows: Int = 30) -> Runtime<Chat> {
        let rt = Runtime(state: Chat(), viewport: Vec2(393, 852), pixelScale: 1) { _, cx in
            let height = max(120, 804 - cx.keyboardInset())
            let list: El<Chat> = col().key("feed").size(393, height)
                .scrollY().keyboardDismissMode(mode).child(el().size(393, Float(60 * rows)))
            let field: El<Chat> = textInput(key: "composer", \.draft).size(393, 48)
            return col().sizeFull().child(list).child(field)
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("composer") }
        _ = rt.frame(at: 0)
        rt.setKeyboardInset(312)
        _ = rt.frame(at: 0)
        #expect(rt.focusedKey == "composer")
        return rt
    }

    @Test func onDragWorksForShortListsAndLeavesDefaultListsAlone() {
        for rows in [2, 30] {
            for mode in [KeyboardDismissMode.none, .onDrag] {
                let rt = chat(mode, rows: rows)
                rt.touchDown(id: 1, at: Vec2(100, 200), time: 0)
                rt.touchMove(id: 1, at: Vec2(100, 230), time: 0.016)
                #expect(rt.keyboardDismissRequested() == (mode == .onDrag))
                #expect(rt.takeKeyboardDismissRequest() == (mode == .onDrag))
                #expect(!rt.takeKeyboardDismissRequest())
                _ = rt.frame(at: 0.05)
                if mode == .onDrag {
                    #expect(rt.focusedKey == nil && rt.keyboardInsetTarget() == 0)
                    #expect(rt.keyboardInset() > 0 && rt.keyboardInset() < 312 && rt.isAnimating)
                } else {
                    #expect(rt.focusedKey == "composer" && rt.keyboardInset() == 312)
                }
                rt.touchUp(id: 1, at: Vec2(100, 230), time: 0.066)
                _ = rt.frame(at: 0.35)
                #expect(rt.keyboardInset() == (mode == .onDrag ? 0 : 312))
            }
        }
    }

    @Test func interactiveDragFollowsEdgeAndRestoresOrDismissesByDistanceAndVelocity() {
        for (end, time, cancelled, dismiss) in [
            (Float(600), 1.0, false, false), (740, 0.8, false, true),
            (760, 0.1, true, false), (600, 0.09, false, true)
        ] {
            let rt = chat(.interactive)
            rt.touchDown(id: 1, at: Vec2(100, 400), time: 0)
            rt.touchMove(id: 1, at: Vec2(100, 420), time: 0.01)
            #expect(!rt.keyboardInteractiveDismissActive())
            rt.touchMove(id: 1, at: Vec2(100, end), time: time * 0.75)
            #expect(rt.keyboardInteractiveDismissActive() && rt.keyboardInset() == 852 - end)
            rt.touchUp(id: 1, at: Vec2(100, end), time: time, cancelled: cancelled)
            #expect(!rt.keyboardInteractiveDismissActive())
            #expect(rt.takeKeyboardDismissRequest() == dismiss)
            _ = rt.frame(at: 0.02)
            #expect((rt.focusedKey == nil) == dismiss)
            #expect(rt.keyboardInsetAnimating())
            _ = rt.frame(at: 0.40)
            #expect(!rt.keyboardInsetAnimating() && rt.keyboardInset() == (dismiss ? 0 : 312))
        }
    }
}
