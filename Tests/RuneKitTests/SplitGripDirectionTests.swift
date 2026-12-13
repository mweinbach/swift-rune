import Rune
import RuneKit
import Testing

@MainActor
struct SplitGripDirectionTests {
    private struct App {
        var sidebar = PaneState(width: 240).range(180, 420)
        var inspector = PaneState(width: 220).range(180, 400)
    }

    @Test("Split grips resize from the mirrored inner edge and restore the original width on Escape",
          arguments: [false, true])
    func gripDirections(rtl: Bool) throws {
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: App(), viewport: Vec2(1000, 600)) { s, _ in
            let split = SplitView<App>(key: "sv") { _ in col().key("body").sizeFull() }
                .reducedMotion(true)
                .sidebar(\.sidebar, current: s.sidebar) { _ in col().key("sidebar-body") }
                .inspector(\.inspector, current: s.inspector) { _ in col().key("inspector-body") }
                .build(s, kit: k)
            return rtl ? split.dir(.rtl) : split
        }
        rt.setSystemReducedMotion(true)
        var time = 0.0
        _ = rt.frame(at: time)
        func tick() {
            time += 1.0 / 60
            _ = rt.frame(at: time)
        }
        func rect(_ key: String) throws -> SIMD4<Float> {
            SIMD4(try #require(rt.elements().first { !$0.exiting && $0.key == key }).rect)
        }
        let body = try rect("body")
        let parts: [(String, KeyPath<App, PaneState>, Float, Float)] = [
            ("sidebar", \.sidebar, 240, 420), ("inspector", \.inspector, 220, 400),
        ]
        for (name, pane, initial, maximum) in parts {
            let panel = "sv-\(name)-pane"
            let grip = "sv-\(name)-grip"
            let left = (name == "sidebar") != rtl
            let sign: Float = left ? 1 : -1
            let tab = try rect(grip)
            let box = try rect(panel)
            if left {
                #expect(box.x < body.x)
                #expect(abs(tab.x + tab.z - (box.x + box.z)) < 0.5)
            } else {
                #expect(box.x > body.x)
                #expect(abs(tab.x - box.x) < 0.5)
            }
            let start = try rt.findClickPoint(grip)
            rt.pointerMove(to: start, at: time)
            rt.pointerDown(at: start, at: time)
            func drag(_ dx: Float) {
                rt.pointerMove(to: Vec2(start.x + dx * sign, start.y), at: time)
                tick()
            }
            drag(60)
            #expect(rt.state[keyPath: pane].width == initial + 60)
            #expect(try rect(panel).z == initial + 60)
            drag(600)
            #expect(rt.state[keyPath: pane].width == maximum)
            drag(100 - initial)
            #expect(rt.state[keyPath: pane].isOpen && rt.state[keyPath: pane].width == 180)
            drag(40 - initial)
            #expect(!rt.state[keyPath: pane].isOpen)
            drag(-20)
            #expect(rt.state[keyPath: pane].isOpen)
            #expect(rt.state[keyPath: pane].width == initial - 20)
            rt.pointerUp(at: Vec2(start.x - 20 * sign, start.y), at: time)
            tick()
            #expect(rt.state[keyPath: pane].width == initial - 20)
            #expect(!rt.state[keyPath: pane].isResizing)

            let next = try rt.findClickPoint(grip)
            rt.pointerMove(to: next, at: time)
            rt.pointerDown(at: next, at: time)
            let end = Vec2(next.x + 40 * sign, next.y)
            rt.pointerMove(to: end, at: time)
            tick()
            #expect(rt.state[keyPath: pane].width == initial + 20)
            _ = rt.keyDown(KeyEvent(key: .escape), at: time)
            tick()
            #expect(rt.state[keyPath: pane].width == initial - 20)
            #expect(!rt.state[keyPath: pane].isResizing)
            rt.pointerUp(at: end, at: time)
            tick()
        }
    }
}
