import Foundation
import Testing
@testable import Rune

@Suite("Scripted accessibility preferences and held modifiers")
struct HeadlessPreferenceTests {
    @Test func flagsAndExplicitClears() throws {
        let args = ToolingArgs.parse(["--prefer", "reduce-motion, increase-contrast", "--text-scale", "12"])
        try args.checkCaptureArguments()
        #expect(args.prefer == .init(reduceMotion: true, increaseContrast: true))
        #expect(args.textScale == 5)
        let rt = Runtime(state: (), viewport: Vec2(180, 120), pixelScale: 1) { _, _ in el() }
        var current = args.initialPreferences
        current.apply(to: rt)
        #expect(rt.systemReducedMotion() && rt.systemIncreasedContrast())
        #expect(rt.systemTextScale() == 5)
        let patch = HeadlessLivePreferences(prefer: .init(reduceMotion: false, reduceTransparency: true))
        current.merge(patch)
        current.apply(to: rt)
        #expect(!rt.systemReducedMotion() && rt.systemReducedTransparency() && rt.systemIncreasedContrast())
        #expect(rt.systemTextScale() == 5)
        for args in [["--prefer", "contrast"], ["--prefer", "reduce-motion,"], ["--text-scale", "nan"], ["--text-scale", "0"]] {
            #expect(throws: ToolingError.self) { try ToolingArgs.parse(args).checkCaptureArguments() }
        }
    }

    @Test func liveScriptPassesThroughRuntimeSetters() throws {
        final class Log { var samples: [HeadlessPreferences] = []; var scale: Float = 0 }
        let log = Log()
        let app = App(title: "Preferences", size: Vec2(160, 80), state: ()) { _, cx in
            log.samples.append(.init(reduceMotion: cx.systemReducedMotion(), reduceTransparency: cx.systemReducedTransparency(),
                                     increaseContrast: cx.systemIncreasedContrast()))
            log.scale = cx.systemTextScale()
            return el()
        }
        var args = ToolingArgs.parse(["--prefer", "increase-contrast", "--text-scale", "1.25"])
        args.scriptArg = #"[{"t":0.02,"prefer":{"reduce_motion":true,"increase_contrast":false},"text_scale":0.1}]"#
        args.atTime = 0.05
        args.pixelScale = 1
        _ = try HeadlessRunner.run(app, args: args)
        #expect(log.samples.first?.increaseContrast == true)
        #expect(log.samples.last?.reduceMotion == true)
        #expect(log.samples.last?.increaseContrast == false)
        #expect(log.scale == 0.25)
        let events = try #require(HeadlessRun.current?.events)
        #expect(events.map(\.event) == [.prefer(.init(reduceMotion: true, increaseContrast: false)), .textScale(0.25)])
    }

    @Test func modifierEventsAndTypeChecks() throws {
        let json = #"[{"hold":"alt+shift"},{"hold":""},{"modifier":"ControlLeft","mods":"ctrl","down":true}]"#
        let events = try HeadlessRunner.parseScript(jsonData: Data(json.utf8))
        #expect(events.count == 4)
        #expect(events.first?.action == .physical(.modifiers(.init(shift: true, alt: true))))
        #expect(events.dropFirst().first?.action == .physical(.modifiers(.none)))
        var ctrl = Mods(ctrl: true)
        #if !os(macOS)
        ctrl.cmd = true
        #endif
        #expect(events.last?.action == .physical(.modifiers(ctrl)))
        for bad in [#"{"hold":"oops"}"#, #"{"modifier":"Fn"}"#, #"{"prefer":{"foo":true}}"#,
                    #"{"prefer":{"reduce_motion":0}}"#, #"{"prefer":{},"unexpected":3}"#,
                    #"{"text_scale":0}"#, #"{"text_scale":true}"#, #"{"text_scale":"1.5"}"#] {
            #expect(throws: ToolingError.self) { try HeadlessRunner.parseScript(jsonData: Data("[\(bad)]".utf8)) }
        }
    }
}
