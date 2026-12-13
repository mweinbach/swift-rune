import Foundation
import Rune
import RuneKit
import Testing

@MainActor
struct ToastProgressTests {
    @Test func countdownHandlesDurationsAndFractions() {
        let running = ToastTimer.running(due: 5)
        #expect(Toast<Int>.countdownFraction(.forever, totalSecs: 5, now: 0) == nil)
        for (now, expected): (Double, Float) in [(0, 1), (2.5, 0.5), (5, 0), (9, 0), (-10, 1), (.nan, 0)] {
            #expect(Toast<Int>.countdownFraction(running, totalSecs: 5, now: now) == expected)
        }
        for total: Double in [0, -3, .nan, .infinity] {
            #expect(Toast<Int>.countdownFraction(running, totalSecs: total, now: 1) == 0)
        }
        #expect(Toast<Int>.countdownFraction(.paused(left: 3), totalSecs: 4, now: .nan) == 0.75)
        #expect(Toast<Int>.countdownFraction(.paused(left: .nan), totalSecs: 4, now: 0) == 0)
        #expect(Toast<Int>.countdownFraction(.running(due: .infinity), totalSecs: 4, now: 1) == 0)
    }

    @Test func barIsPinnedClampedAndTransparentToClicks() throws {
        struct Model {
            var progress: Float?
            var height: Float = 3
            var closed = 0
        }
        let kit = Kit.neutral(dark: true)
        let color = Color(r: 0.7, g: 0.4, b: 0.1, a: 1)
        let rt = Runtime(state: Model(), viewport: Vec2(600, 400)) { state, _ in
            var toast = Toast<Model>("job", "Uploading").width(300).description("Working…")
                .onClose { state in state.closed += 1 }.progressColor(color).progressHeight(state.height)
                .role("alert").liveRegion(.polite).child(text("One of four").key("counter"))
            if let progress = state.progress { toast = toast.progress(progress) }
            return col().wFull().hFull().child(ToastRegion<Model>().toast(toast.build(kit)).build(kit))
        }
        var now = 0.0
        func settle() {
            for dt in [0.016, 0.5] { now += dt; _ = rt.frame(at: now) }
        }
        func info(_ key: String) -> ElementInfo? {
            rt.elements().first { !$0.exiting && $0.key == key }
        }
        settle()
        #expect(info("progress") == nil && info("progress-fill") == nil && info("progress-clip") == nil)
        #expect(info("job")?.role == .alert && info("counter")?.text == "One of four")
        let baseHeight = try #require(info("job")).target[3]
        rt.update(at: now) { state, _ in state.progress = 0.4 }
        settle()
        let card = try #require(info("job")).target
        let track = try #require(info("progress")).target
        let fill = try #require(info("progress-fill"))
        #expect(abs(card[3] - baseHeight) < 0.5)
        #expect(abs(track[2] - 300) < 0.5 && abs(track[3] - 3) < 0.5)
        #expect(abs(track[1] + track[3] - card[1] - card[3]) < 0.5)
        #expect(abs(fill.target[2] - 120) < 0.5)
        #expect(fill.fill == color)
        for (input, width): (Float, Float) in [(-0.5, 0), (.nan, 0), (-.infinity, 0), (1.8, 300), (.infinity, 300)] {
            rt.update(at: now) { state, _ in state.progress = input }
            settle()
            #expect(abs((info("progress-fill")?.target[2] ?? -1) - width) < 0.5)
        }
        for (height, expected): (Float, Float) in [(5, 5), (-4, 0), (.nan, 3)] {
            rt.update(at: now) { state, _ in state.height = height }
            settle()
            #expect(abs((info("progress")?.target[3] ?? -1) - expected) < 0.5)
        }
        let tree = rt.accessibilityJSON(pretty: false)
        #expect(!tree.contains("progress-fill") && !tree.contains("progress-clip"))
        #expect(tree.contains("live-polite") && !tree.contains("live-assertive"))
        let close = try #require(info("close")).rect
        let point = Vec2(close[0] + close[2] / 2, close[1] + close[3] / 2)
        rt.pointerDown(at: point, at: now)
        rt.pointerUp(at: point, at: now)
        settle()
        #expect(rt.state.closed == 1)
    }

    @Test func hoverFreezesAndReshowResetsCountdown() throws {
        struct Model {
            var stack = ToastStack<String>()
            var now = 0.0
        }
        let kit = Kit.neutral(dark: true)
        var initial = Model()
        #expect(initial.stack.step(.shown(key: "saved", options: "Saved", secs: 4, now: 0)) == [.wakeAt(4)])
        let rt = Runtime(state: initial, viewport: Vec2(600, 400)) { state, _ in
            var region = ToastRegion<Model>()
            for entry in state.stack.entries {
                let toast = Toast<Model>(entry.key, entry.options).width(200)
                    .countdown(entry.timer, totalSecs: 4, now: state.now)
                    .onHoverChange { state, over, tx in
                        let event: ToastEvent<String> = over ? .pointerOver(now: state.now) : .pointerLeft(now: state.now)
                        for effect in state.stack.step(event) {
                            if case .wakeAt(let due) = effect { tx.wakeAt(due) }
                        }
                    }
                region = region.toast(toast.build(kit))
            }
            return col().wFull().hFull().child(region.build(kit))
        }
        var now = 0.0
        func width() -> Float? {
            now += 0.3
            _ = rt.frame(at: now)
            now += 0.3
            _ = rt.frame(at: now)
            return rt.elements().first { !$0.exiting && $0.key == "progress-fill" }?.target[2]
        }
        #expect(width() == 200)
        rt.update(at: now) { state, _ in state.now = 1 }
        #expect(width() == 150)
        let target = try #require(rt.elements().first { $0.key == "saved" }).target
        rt.pointerMove(to: Vec2(target[0] + 10, target[1] + 10), at: now)
        #expect(width() == 150)
        #expect(rt.state.stack.front?.timer == .paused(left: 3))
        rt.update(at: now) { state, _ in
            state.now = 10
            state.stack.step(.tick(now: 10))
        }
        #expect(width() == 150)
        rt.pointerMove(to: .zero, at: now)
        #expect(width() == 150)
        #expect(rt.state.stack.front?.timer == .running(due: 13))
        rt.update(at: now) { state, _ in state.now = 12 }
        #expect(width() == 50)
        rt.update(at: now) { state, _ in state.stack.step(.shown(key: "saved", options: "Saved again", secs: 4, now: 12)) }
        #expect(width() == 200)
        rt.update(at: now) { state, _ in state.stack.step(.shown(key: "saved", options: "Pinned", secs: nil, now: 12)) }
        #expect(width() == nil)
    }
}
