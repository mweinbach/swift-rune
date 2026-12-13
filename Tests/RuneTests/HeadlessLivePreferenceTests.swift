import Foundation
import Testing
@testable import Rune

@Suite("Live accessibility overrides in headless windows")
struct HeadlessLivePreferenceTests {
    private final class Log {
        var holds: [HeadlessPreferences] = []
        var scales: [Float] = []

        func record(_ state: HeadlessPreferences, _ scale: Float) {
            holds.append(state)
            scales.append(scale)
        }
    }

    @Test func sparseTreeReflectsMemoRebuildsAndEffectiveBlur() throws {
        let log = Log()
        let rt = Runtime(state: log, viewport: Vec2(400, 80), pixelScale: 1) { state, cx in
            let prefer = HeadlessPreferences(reduceMotion: cx.systemReducedMotion(),
                                             reduceTransparency: cx.systemReducedTransparency(),
                                             increaseContrast: cx.systemIncreasedContrast())
            let scale = cx.systemTextScale()
            return memo("prefs-card", deps: 0) {
                state.record(prefer, scale)
                return col().size(400, 80).child(
                    el().key("glass").size(60 * scale, 30)
                        .bg(Color(r: 0.2, g: 0.4, b: 0.8, a: 0.6)).backdropBlur(12))
            }
        }
        let steps = try HeadlessRunner.parseScript(jsonData: Data("""
        [
            {"t":0.1,"prefer":{"reduce_motion":true,"reduce_transparency":true}},
            {"t":0.2,"text_scale":1.5},
            {"t":0.3,"text_scale":9.0},
            {"t":0.4,"text_scale":0.05},
            {"t":0.5,"prefer":{"reduce_motion":false,"reduce_transparency":false},"text_scale":1.0}
        ]
        """.utf8))
        #expect(steps.count == 6)
        func advance(_ time: Double) -> [String: Any] {
            for step in steps where step.t == time {
                switch step.action {
                case .prefer(let patch): patch.apply(to: rt)
                case .textScale(let scale): rt.setSystemTextScale(scale)
                default: Issue.record("Unexpected preference event")
                }
            }
            _ = rt.frame(at: time)
            return rt.enrichedTreeJSON(realTime: time, applyHook: false)
        }
        func blur(_ tree: [String: Any]) -> Double? {
            let elements = tree["elements"] as? [[String: Any]]
            return elements?.first(where: { $0["key"] as? String == "glass" })?["backdropBlur"] as? Double
        }

        let plain = advance(0)
        #expect(plain["prefer"] == nil && plain["text_scale"] == nil)
        #expect(plain["reduced_motion"] as? Bool == false)
        #expect(blur(plain) == 12)
        #expect(log.holds == [.init(reduceMotion: false, reduceTransparency: false, increaseContrast: false)])

        let changed = advance(0.1)
        #expect(log.holds.count == 2)
        #expect(log.holds.last == .init(reduceMotion: true, reduceTransparency: true, increaseContrast: false))
        #expect(changed["prefer"] as? [String: Bool] == ["reduce_motion": true, "reduce_transparency": true])
        #expect(changed["reduced_motion"] as? Bool == true)
        #expect(changed["text_scale"] == nil)
        #expect(blur(changed) == 0)

        let scaled = advance(0.2)
        #expect(log.scales == [1, 1, 1.5])
        #expect(scaled["text_scale"] as? Double == 1.5)
        #expect(rt.element(byKey: "glass")?.rect[2] == 90)
        #expect(advance(0.3)["text_scale"] as? Double == 5)
        #expect(advance(0.4)["text_scale"] as? Double == 0.25)
        let reset = advance(0.5)
        #expect(log.scales == [1, 1, 1.5, 5, 0.25, 1])
        #expect(reset["prefer"] == nil && reset["text_scale"] == nil)
        #expect(reset["reduced_motion"] as? Bool == false)
        #expect(blur(reset) == 12)
    }

    @Test func reducedMotionSkipsTravelFromFirstFrame() throws {
        func make(_ flags: [String]) -> Runtime<Float> {
            let runtime = Runtime(state: Float(40), viewport: Vec2(240, 100), pixelScale: 1) { width, _ in
                col().size(240, 100).child(
                    el().key("box").size(width, 40).bg(.white)
                        .frameMotion(Anim<Float>(curve: .linear(0.4))))
            }
            ToolingArgs.parse(flags).initialPreferences.apply(to: runtime)
            _ = runtime.frame(at: 0)
            runtime.update(at: 0) { width, _ in width = 160 }
            return runtime
        }
        let normal = make([])
        _ = normal.frame(at: 0)
        _ = normal.frame(at: 0.1)
        #expect(normal.isAnimating)
        #expect(try #require(normal.element(byKey: "box")).rect[2] < 150)

        let reduced = make(["--prefer", "reduce-motion"])
        _ = reduced.frame(at: 1.0 / 60)
        #expect(!reduced.isAnimating)
        #expect(try #require(reduced.element(byKey: "box")).rect[2] == 160)
    }

    @Test func windowsInheritUnsetFieldsAndLivePatchesReachEveryMember() throws {
        func specification(_ key: String, _ log: Log) -> AppWindowSpec<Void> {
            let app = App(title: key, size: Vec2(90, 50), state: ()) { _, cx in
                log.record(.init(reduceMotion: cx.systemReducedMotion(),
                                 reduceTransparency: cx.systemReducedTransparency(),
                                 increaseContrast: cx.systemIncreasedContrast()), cx.systemTextScale())
                return el().size(90, 50)
            }
            return AppWindowSpec(app: app)
        }

        let leftLog = Log(), rightLog = Log()
        let left = specification("left", leftLog).args(["--prefer", "reduce-transparency", "--text-scale", "1.6"])
        let right = specification("right", rightLog)
        var args = ToolingArgs.parse(["--prefer", "reduce-motion,increase-contrast", "--text-scale", "1.2"])
        let hosted = HeadlessHostedWindow(spec: left, handle: nil, secondary: false,
            config: HeadlessPoolWindowConfig(args: args, selected: true, applyScene: true, scale: 1,
                                             dark: false, wake: HeadlessWakeSignal()))
        let inherited = hosted.runtime.treeJSON(realTime: 0)
        #expect(inherited["text_scale"] as? Double == 1.6)
        #expect(inherited["prefer"] as? [String: Bool] == [
            "reduce_motion": true, "reduce_transparency": true, "increase_contrast": true
        ])

        let a = DesktopWindow(key: "left", spec: left, scale: 1)
        let b = DesktopWindow(key: "right", spec: right, scale: 1)
        let desktop = try VirtualDesktop.fromScript(object: nil, scale: 1, size: (180, 50))
        args.scriptArg = #"[{"t":0.02,"prefer":{"reduce_motion":false},"text_scale":1.3}]"#
        args.pixelScale = 1
        args.atTime = 0.05
        _ = try VirtualDesk.runHeadlessDesktop(
            members: [a, b], args: args, options: RunOptions(), desktop: desktop,
            backdropRGBA: Array(repeating: 0, count: 180 * 50 * 4), width: 180, height: 50)
        #expect(leftLog.scales.first == 1.6)
        #expect(rightLog.scales.first == 1.2)
        #expect(leftLog.holds.first?.reduceTransparency == true)
        #expect(rightLog.holds.first?.reduceTransparency == false)
        for log in [leftLog, rightLog] {
            #expect(log.holds.first?.reduceMotion == true)
            #expect(log.holds.last?.reduceMotion == false)
            #expect(log.holds.last?.increaseContrast == true)
            #expect(log.scales.last == 1.3)
        }
        #expect(a.runtime.treeJSON(realTime: 0.05)["text_scale"] as? Double == 1.3)
    }
}
