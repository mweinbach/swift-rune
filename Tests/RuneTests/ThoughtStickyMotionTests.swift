// crates/rune/src/runtime/tests/thought_sticky.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Nested sticky disclosure motion")
struct ThoughtStickyMotionTests {
    private enum Phase { case closed, open, closing }
    private struct Timeline {
        var phase: Phase = .closed
        var virtualized: Bool
        var body: Float
    }

    private static func thought(_ state: Timeline) -> El<Timeline> {
        let head: El<Timeline> = el().key("thought-header").wFull().h(28).bg(.white).stickyTop(28)
        var thought = col().key("thought").wFull().child(head)
        if state.phase != .closed {
            var slot: El<Timeline> = col().key("body-slot").wFull()
            if state.phase == .closing { slot = slot.h(0) }
            let body: El<Timeline> = el().key("body").wFull().h(state.body).bg(.white).transition(.none)
            thought = thought.child(slot.child(body))
        }
        let row = col().wFull().foldGlide(Spring(duration: 0.18, bounce: 0)).child(thought)
        return state.phase == .closing ? row.clipSoft(0) : row
    }

    private static func group(_ state: Timeline) -> El<Timeline> {
        var inner: El<Timeline> = col().key("steps").wFull().growth()
        if state.virtualized {
            inner = inner.virtualRows(count: 2, estimatedRowHeight: 100, key: { _, index in
                ["thought-row", "tool"][index]
            }, build: { state, index in
                index == 0 ? thought(state) : el().wFull().h(100)
            })
        } else {
            inner = inner.children([thought(state).key("thought-row"), el().key("tool").wFull().h(100)])
        }
        let group = col().key("group").wFull()
            .child(el().key("group-header").wFull().h(28).bg(.white).stickyTop())
            .child(inner)
        return col().wFull().foldGlide(Spring(duration: 0.18, bounce: 0)).child(group)
    }

    private static func timeline(_ state: Timeline, _ cx: Cx<Timeline>) -> El<Timeline> {
        func row(_ state: Timeline, _ i: Int) -> El<Timeline> {
            switch i {
            case 0: el().wFull().h(2000)
            case 1: el().key("bubble").wFull().h(72).bg(.white)
            case 2: group(state)
            default: el().wFull().h(60)
            }
        }
        var stack: El<Timeline> = col().key("stack").wFull().growth()
        let keys = ["history", "user", "group-row", "tail"]
        if state.virtualized {
            stack = stack.virtualRows(count: 4, estimatedRowHeight: 100, key: { _, i in keys[i] }, build: row)
        } else {
            stack = stack.children(keys.indices.map { row(state, $0).key(keys[$0]) })
        }
        return col().key("scroll").size(400, 600).scrollY(stickBottom: true).child(stack)
    }

    private func runtime(virtual: Bool = true, body: Float = 1400, observesSlot: Bool = false) -> Runtime<Timeline> {
        let start = Timeline(virtualized: virtual, body: body)
        return Runtime(state: start, viewport: Vec2(400, 600), pixelScale: 1) { state, cx in
            if observesSlot { _ = cx.layout("body-slot") }
            return Self.timeline(state, cx)
        }
    }

    @Test(arguments: [false, true], [Float(240), 1400])
    func nestedMotion(virtual: Bool, body: Float) throws {
        for fps: Double in [60, 120] {
            let rt = runtime(virtual: virtual, body: body)
            var tick = 0
            func step() {
                tick += 1
                _ = rt.frame(at: Double(tick) / fps)
            }
            _ = rt.frame(at: 0)
            for _ in 0..<8 { step() }
            var failures: [String] = []
            var count = 0
            func check(_ pass: Bool, _ failure: @autoclosure () -> String) {
                if !pass {
                    if failures.count < 8 { failures.append(failure()) }
                    count += 1
                }
            }
            for phase in [Phase.open, .closing, .open, .closing] {
                rt.update { state, _ in state.phase = phase }
                for frame in 0..<120 {
                    step()
                    let elements = rt.elements()
                    func visible(_ key: String) -> ElementInfo? { elements.first { $0.key == key && !$0.exiting } }
                    let scroll = try #require(visible("scroll"))
                    let user = 2000 - scroll.scrolled[1]
                    let group = try #require(visible("group-header"))
                    let thought = try #require(visible("thought-header"))
                    let content = try #require(visible("body"))
                    if let bubble = visible("user") {
                        check(abs(bubble.rect[1] - user) < 0.5, "\(phase) frame \(frame), bubble \(bubble.rect[1]) vs \(user)")
                        let expected = max(0, min(user + 72, 600) - max(user, 0))
                        check(abs(bubble.visible[3] - expected) <= 1, "bubble visibility \(bubble.visible[3]) vs \(expected)")
                    } else {
                        check(user + 72 <= 0, "on-screen bubble unmounted at \(user)")
                    }
                    for (header, y) in [(group, max(user + 72, 0)), (thought, max(user + 100, 28))] {
                        check(abs(header.rect[1] - y) <= 0.5 && abs(header.visible[3] - 28) <= 0.5,
                              "\(phase) frame \(frame) \(header.key ?? "") y=\(header.rect[1]) vs \(y), visible \(header.visible[3])")
                    }
                    check(abs(content.rect[1] - (user + 128)) <= 0.5,
                          "\(phase) frame \(frame) body \(content.rect[1]) vs \(user + 128)")
                }
                if phase == .closing {
                    rt.update { state, _ in state.phase = .closed }
                    for _ in 0..<60 { step() }
                }
            }
            #expect(count == 0, "at \(fps) fps, \(failures)")
            #expect(!rt.isAnimating)
            #expect(rt.slice2State.foldSections.isEmpty)
        }
    }

    @Test func nestedMotionGate() {
        let run = MotionGateRun(runtime(), hz: 120)
        run.idle(0.2)
        run.step()
        for phase in [Phase.open, .closing, .open, .closing] {
            run.act("toggle thought") { rt in rt.update { state, _ in state.phase = phase } }
            run.play(1)
        }
        let bad = run.finish().filter { finding in
            ["group-header", "thought-header", "/body", "/user"].contains { finding.element.contains($0) }
        }
        #expect(bad.isEmpty)
    }

    @Test(arguments: [true, false])
    func nestedTracksFollowOneAnalyticSpring(virtual: Bool) throws {
        // Exercise both kinds of retry. A shifted virtual window and a changed
        // layout read each need another solve without spending a second tick.
        let rt = runtime(virtual: virtual, observesSlot: !virtual)
        var tick = 0
        func step() {
            tick += 1
            _ = rt.frame(at: Double(tick) / 120)
        }
        _ = rt.frame(at: 0)
        for _ in 0..<30 { step() }
        var nestedError: Float = 0, analyticError: Float = 0
        let spring = Spring(duration: 0.18, bounce: 0)
        for phase in [Phase.open, .closing] {
            rt.update { state, _ in state.phase = phase }
            let (from, to): (Float, Float) = phase == .open ? (156, 1556) : (1556, 156)
            for frame in 0..<120 {
                step()
                func height(_ key: String) throws -> Float {
                    let path = try #require(rt.element(byKey: key)?.path)
                    return try #require(rt.growthRows["fold:" + path]?.track.h)
                }
                let outer = try height("group-row"), inner = try height("thought-row")
                let h = spring.sample(from: from, velocity: 0, target: to, at: Float(frame + 1) / 120).position
                nestedError = max(nestedError, abs(outer - inner - 128))
                analyticError = max(analyticError, abs(outer - h))
            }
        }
        #expect(nestedError < 0.01)
        #expect(analyticError < 1)
    }
}
