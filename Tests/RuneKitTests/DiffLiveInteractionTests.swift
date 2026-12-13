import Rune
import RuneKit
import Testing

/// A debug live-only check compares two views of the same scene. Hover and
/// scrolling may be in flight, or a text selection may be held during the check.
@MainActor
struct DiffLiveInteractionTests {
    @Test(arguments: [DiffMode.unified, .split], [false, true])
    func checkDuringHoverScrollAndSelection(mode: DiffMode, wrap: Bool) throws {
        let old = (1...400).map { "let value_\($0) = compute(\($0));\n" }.joined()
        let new = (1...400).map {
            "let value_\($0) = compute(\($0))" + ($0 % 3 == 0 ? " + 1;\n" : ";\n")
        }.joined()
        var state = DiffState(diff: FileDiff.fromTexts(path: "a.rs", old: old, new: new))
        state.setMode(mode)
        state.setWrap(wrap)
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(
            state: state, viewport: Vec2(900, 180), pixelScale: 2,
            onKey: { state, event, tx in
                if event.key == .f(6) {
                    state.setMode(state.mode == .split ? .unified : .split)
                }
                tx.liveOnly()
                return true
            },
            view: { state, cx in
                let diff = DiffView<DiffState>(key: "diff", kit: kit, get: { $0 }, set: { $0 = $1 })
                return col().sizeFull().child(diff.build(state: state, cx: cx))
            }
        )
        var time = 0.0
        func tick() {
            time += 1 / 60
            _ = rt.frame(at: time)
        }
        func probe(_ key: Key = .f(5)) {
            // The diagnostics deliberately throttle probes for 250 ms after a commit.
            time += 0.3
            rt.checkLiveOnly(true)
            _ = rt.keyDown(KeyEvent(key: key), at: time)
            tick()
            rt.checkLiveOnly(false)
        }
        func sweep(_ x: Float) {
            // Cross several cells in each pane, including an edited line.
            for y: Float in [44, 67, 90, 113, 136] {
                rt.pointerMove(to: Vec2(x, y), at: time)
                tick()
            }
            probe()
        }
        rt.checkLiveOnly(false)
        _ = rt.frame(at: time)
        rt.settleAll()
        tick()
        sweep(300)
        sweep(700)
        rt.wheel(WheelEvent(dx: 0, dy: -900), at: Vec2(400, 110), now: time)
        for _ in 0..<3 { tick() }
        probe()
        sweep(300)
        rt.pointerDown(at: Vec2(260, 90), at: time)
        for i in 1...4 {
            let point = Vec2(260 + Float(i * 60), 90 + Float(i * 12))
            rt.pointerMove(to: point, at: time)
            tick()
        }
        probe()
        rt.pointerUp(at: Vec2(500, 138), at: time)
        tick()
        probe()
        sweep(300)
        #expect(rt.liveOnlyWarnings.isEmpty)

        #if DEBUG
        #expect(rt.liveChecks >= 4)
        #endif

        // Prove the probes are active. F6 also changes the displayed diff mode.
        time += 0.3
        _ = rt.frame(at: time)
        probe(.f(6))
        #expect(rt.state.mode != mode)
        #if DEBUG
        #expect(rt.liveOnlyWarnings.count == 1)
        #else
        #expect(rt.liveOnlyWarnings.isEmpty)
        #endif
    }
}
