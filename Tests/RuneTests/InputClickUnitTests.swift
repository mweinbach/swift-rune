import Testing
@testable import Rune

@Suite("Text field multi-click selection units")
struct InputClickUnitTests {
    #if os(Windows)
    private static let suffix = " "
    #else
    private static let suffix = ""
    #endif

    private typealias Form = InputClickFixture.Form

    private func click(_ rt: Runtime<Form>, _ point: Vec2, _ now: Double) {
        rt.pointerDown(at: point, at: now)
        rt.pointerUp(at: point, at: now + 0.005)
        _ = rt.frame(at: now + 0.01)
    }

    @Test func repeatClicksStopAtTheHardLine() throws {
        let rt = InputClickFixture.runtime()
        let point = try InputClickFixture.pointAtByte(rt, "single", 2)
        click(rt, point, 0.01)
        #expect(rt.state.single.cursor == rt.state.single.anchor)
        #expect(rt.state.single.cursor > 0 && rt.state.single.cursor < 4)
        click(rt, point, 0.03)
        #expect(rt.state.single.selectedText == "make" + Self.suffix)
        click(rt, point, 0.05)
        #expect(rt.state.single.selectedText == rt.state.single.text)
        click(rt, point, 0.07)
        #expect(rt.state.single.selectedText == rt.state.single.text)
        #expect(rt.state.presses == 0 && rt.state.drags.isEmpty)

        let second = try InputClickFixture.pointAtByte(rt, "multi", 18)
        click(rt, second, 0.09)
        click(rt, second, 0.11)
        #expect(rt.state.multi.selectedText == "second" + Self.suffix)
        click(rt, second, 0.13)
        #expect(rt.state.multi.selectedText == "second line there\n")
        click(rt, second, 0.15)
        #expect(rt.state.multi.selectedText == "second line there\n")
    }

    @Test func crossingTheOriginKeepsTheWholeWordAtTheAnchor() throws {
        let rt = InputClickFixture.runtime()
        let start = try InputClickFixture.pointAtByte(rt, "single", 6)
        let end = try InputClickFixture.pointAtByte(rt, "single", 17)
        let back = try InputClickFixture.pointAtByte(rt, "single", 1)
        rt.pointerDown(at: start, at: 0.1)
        _ = rt.frame(at: 0.11)
        let anchor = rt.state.single.anchor
        rt.pointerMove(to: end, at: 0.12)
        rt.pointerUp(at: end, at: 0.13)
        _ = rt.frame(at: 0.14)
        #expect(rt.state.single.anchor == anchor)
        #expect(rt.state.single.cursor > 15 && rt.state.single.cursor < 22)
        click(rt, start, 1.0)
        rt.pointerDown(at: start, at: 1.02)
        _ = rt.frame(at: 1.03)
        #expect(rt.state.single.selectedText == "the" + Self.suffix)
        rt.pointerMove(to: end, at: 1.04)
        _ = rt.frame(at: 1.05)
        #expect(rt.state.single.selectedText == "the title smaller")
        #expect(rt.state.single.anchor == 5 && rt.state.single.cursor == 22)
        rt.pointerMove(to: back, at: 1.06)
        rt.pointerUp(at: back, at: 1.07)
        _ = rt.frame(at: 1.08)
        #expect(rt.state.single.selectedText == "make the" + Self.suffix)
        #expect(rt.state.single.anchor == 8 + Self.suffix.count && rt.state.single.cursor == 0)
        #expect(rt.state.presses == 0 && rt.state.drags.isEmpty)
    }

    @Test func dragsExtendAcrossParagraphsByTheInitialClickUnit() throws {
        let rt = InputClickFixture.runtime()
        let first = try InputClickFixture.pointAtByte(rt, "multi", 7)
        let second = try InputClickFixture.pointAtByte(rt, "multi", 18)
        let third = try InputClickFixture.pointAtByte(rt, "multi", 46)
        for byLine in [false, true] {
            let t: Double = byLine ? 1.0 : 0.02
            click(rt, second, t)
            if byLine { click(rt, second, t + 0.02) }
            rt.pointerDown(at: second, at: t + 0.04)
            _ = rt.frame(at: t + 0.05)
            #expect(rt.state.multi.selectedText == (byLine ? "second line there\n" : "second" + Self.suffix))
            rt.pointerMove(to: third, at: t + 0.06)
            _ = rt.frame(at: t + 0.07)
            #expect(rt.state.multi.anchor == 16 && rt.state.multi.cursor == rt.state.multi.text.utf8.count)
            rt.pointerMove(to: first, at: t + 0.08)
            rt.pointerUp(at: first, at: t + 0.09)
            _ = rt.frame(at: t + 0.10)
            #expect(rt.state.multi.cursor == (byLine ? 0 : 6))
            #expect(rt.state.multi.anchor == (byLine ? 34 : 22 + Self.suffix.count))
        }
    }

    @Test func rightHalfWordHitAndCustomKeyReset() throws {
        let rt = InputClickFixture.runtime()
        let point = try InputClickFixture.pointInCluster(rt, "single", 3, 0.8)
        click(rt, point, 0.01)
        #expect(rt.state.single.cursor == 4)
        click(rt, point, 0.04)
        #expect(rt.state.single.selectedText == "make" + Self.suffix)
        _ = rt.keyDown(KeyEvent(key: .f(2)), at: 0.06)
        _ = rt.frame(at: 0.07)
        click(rt, point, 0.08)
        #expect(rt.state.single.text.hasPrefix("!"))
        #expect(rt.state.single.anchor == rt.state.single.cursor)
    }
}
