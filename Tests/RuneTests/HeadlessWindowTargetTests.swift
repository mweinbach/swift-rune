import Foundation
import Testing
@testable import Rune

@Suite("Scripted capture targets", .serialized)
struct HeadlessWindowTargetTests {
    private let screen = VirtualDesktop.single(scale: 1)

    private func window(_ key: String, visible: Bool = true, through: Bool = false,
                        clipped: Bool = false) -> AppWindowSpec<Void> {
        let app = App(title: key, size: Vec2(200, 120), state: ()) { _, _ in
            col().size(200, 120)
                .child(el().key(key + "-only").size(80, 20))
                .child(el().key("body").size(100, 60).absolute(x: 10, y: clipped ? 200 : 50))
        }.windowOptions(WindowOptions(clickThrough: through, visible: visible))
        return .fromApp(key, app)
    }

    private func pool(_ windows: [AppWindowSpec<Void>], args: ToolingArgs) -> HeadlessWindowPool {
        let wake = HeadlessWakeSignal()
        let hosts = windows.map { spec in
            HeadlessHostedWindow(spec: spec, handle: nil, secondary: false,
                config: HeadlessPoolWindowConfig(args: args, selected: args.windowName == spec.key,
                                                 applyScene: false, scale: 1, dark: true, wake: wake))
        }
        let pool = HeadlessWindowPool(windows: hosts, args: args, desktop: screen, scale: 1, dark: true, wake: wake)
        for host in hosts { host.step(dt: 0, desktop: screen, realT: 0) }
        return pool
    }

    private func move(_ key: String) -> ScriptStep {
        ScriptStep(t: 0, position: .key(key), action: .move)
    }

    @Test func selectedHiddenOrClickThroughWindowKeepsCaptureAndScopesKeys() throws {
        for through in [false, true] {
            let args = ToolingArgs.parse(["--window", "compose", "--scale", "1"])
            let host = pool([window("main"), window("compose", visible: through, through: through)], args: args)
            #expect(host.active == 1 && host.capture == 1 && host.windows[1].visible == through)
            let (target, point) = try host.resolveScriptTarget(move("body"))
            #expect(target == 1 && point == Vec2(60, 80))
            let down = ScriptStep(t: 0.1, position: .key("body"), action: .down(.primary, .none))
            let (pressed, start) = try host.resolveScriptTarget(down)
            #expect(pressed == 1 && start == point && host.pointerCaptured == 1)
            _ = host.drainAll(args: args, desktop: screen, t: 0.12, currentFrame: 7)
            #expect(host.pointerCaptured == 1 && host.active == 1)
            let up = ScriptStep(t: 0.2, position: .relative(0, 0), action: .up(.primary, .none))
            let (released, _) = try host.resolveScriptTarget(up)
            #expect(released == 1 && host.pointerCaptured == nil)
            #expect(host.anyHasKey("compose-only") && !host.anyHasKey("main-only"))
            #expect(throws: ToolingError.self) { try host.resolveScriptTarget(move("main-only")) }
            #expect(host.active == 1)
        }
    }

    @Test func clippedKeyDoesNotSelectVisibleNamesake() throws {
        let args = ToolingArgs.parse(["--window", "compose"])
        let host = pool([window("main"), window("compose", clipped: true)], args: args)
        #expect(throws: ToolingError.self) { try host.resolveScriptTarget(move("body")) }
        let toward = ScriptStep(t: 0, position: .toward("main-only", 0.5), action: .move)
        #expect(throws: ToolingError.self) { try host.resolveScriptTarget(toward) }
        #expect(host.active == 1)
        let fallback = pool([window("main"), window("compose")], args: ToolingArgs())
        let (other, _) = try fallback.resolveScriptTarget(move("compose-only"))
        #expect(other == 1)
    }

    @Test func capturedDragUsesKeyLookupUntilItHasASavedEndpoint() throws {
        let host = pool([window("main"), window("compose")], args: ToolingArgs())
        try host.selectWindow("main")
        let down = ScriptStep(t: 0, position: .key("main-only"), action: .down(.primary, .none))
        let other = ScriptStep(t: 0.1, position: .toward("compose-only", 1), action: .move)
        let body = ScriptStep(t: 0.2, position: .toward("body", 0.5), action: .move)
        #expect(try host.resolveScriptTarget(down).0 == 0)
        #expect(try host.resolveScriptTarget(other).0 == 1)
        #expect(host.pointerCaptured == 0)
        #expect(try host.resolveScriptTarget(down).0 == 0)
        let (target, midpoint) = try host.resolveScriptTarget(body)
        #expect(target == 0 && midpoint == Vec2(50, 45))
        let (saved, end) = try host.resolveScriptTarget(other)
        #expect(saved == 0 && end == Vec2(60, 80))
        #expect(try host.resolveScriptTarget(down).0 == 0)
        #expect(try host.resolveScriptTarget(other).0 == 1)
    }

    @Test func dynamicTargetBeatsVisibleSiblingAndAllowsExplicitSwitches() throws {
        try RuneMultiWindow.withOpenedScope {
            let args = ToolingArgs.parse(["--window", "compose"])
            let host = pool([window("main")], args: args)
            #expect(host.capture == nil && host.active == 0)
            _ = RuneMultiWindow.openWindow(window("compose", visible: false))
            _ = RuneMultiWindow.openWindow(window("helper"))
            let opened = host.drainOpened(args: args, desktop: screen, currentFrame: 1, startup: false)
            #expect(opened && host.capture == 1 && host.active == 1)
            #expect(try host.resolveScriptTarget(move("compose-only")).0 == 1)
            try host.selectWindow("main")
            #expect(try host.resolveScriptTarget(move("main-only")).0 == 0)
            #expect(throws: ToolingError.self) { try host.resolveScriptTarget(move("compose-only")) }
            try host.selectWindow("compose")
            #expect(try host.resolveScriptTarget(move("compose-only")).0 == 1)
            host.windows[1].close()
            host.settleActive()
            #expect(host.windows[1].finished)
            #expect(try host.resolveScriptTarget(move("main-only")).0 == 0)
        }
    }

    private final class Edits {
        var primary = ""
        var body = ""
        var to = ""
    }

    @Test func hiddenSharedWindowReceivesTypingIMEAndFocus() throws {
        struct Form {
            var primary = TextEdit()
            var body = TextEdit()
            var to = TextEdit()
        }
        let result = Edits()
        var app = App(title: "Main", size: Vec2(220, 150), state: Form()) { state, _ in
            result.primary = state.primary.text
            return textInput(key: "body", \Form.primary).size(180, 50)
        }
        app.sharedWindow(SharedWindowSpec<Form>("compose", title: "Compose", size: Vec2(200, 140)) { state, _ in
            result.body = state.body.text
            result.to = state.to.text
            return col().size(200, 140)
                .child(textInput(key: "to", \Form.to).size(160, 40))
                .child(textInput(key: "body", \Form.body).size(160, 60))
        }.options(WindowOptions(visible: false)))
        var args = try ToolingArgs.parseChecked([
            "--force-cpu", "--window", "compose", "--scale", "1", "--at", "0.45"
        ])
        args.scriptArg = """
        {"events":[
          {"t":0.05,"hold":0.05,"type":"tap","key":"body"},
          {"t":0.15,"type":"type","text":"hi","every":0.02},
          {"t":0.22,"type":"ime","commit":"!"},
          {"t":0.25,"focus_key":"to"},
          {"t":0.28,"type":"type","text":"ok","every":0.02}
        ]}
        """
        let capture = try HeadlessRunner.run(app, args: args)
        #expect(capture.windowKeys == ["main", "compose"])
        #expect(result.primary.isEmpty)
        #expect(result.body == "hi!")
        #expect(result.to == "ok")
    }

    @Test func firstPollCanOpenTheTimeZeroTarget() throws {
        final class Counts { var opened = false; var primary = 0; var compose = 0 }
        let counts = Counts()
        let app = App(title: "Main", size: Vec2(120, 80), state: counts) { _, _ in
            el().key("target").size(120, 80).onPress { state in state.primary += 1 }
        }.poll { state, _, tx in
            if !state.opened {
                state.opened = true
                tx.openSharedWindow(SharedWindowSpec<Counts>("compose", title: "Compose", size: Vec2(100, 60)) { _, _ in
                    el().key("target").size(100, 60).onPress { state in state.compose += 1 }
                }.options(WindowOptions(visible: false)))
            }
            return false
        }
        var args = try ToolingArgs.parseChecked([
            "--force-cpu", "--window", "compose", "--scale", "1", "--at", "0.1"
        ])
        args.scriptArg = #"[{"t":0.0,"type":"tap","key":"target"}]"#
        _ = try HeadlessRunner.run(app, args: args)
        #expect(counts.opened && counts.primary == 0 && counts.compose == 1)
    }
}


extension HeadlessWindowTargetTests {
    @Test func mainArgumentsAreConsumedOnceAndPerWindowArgumentsStayLocal() throws {
        let app = App(title: "Root", size: Vec2(160, 64), state: false) { selected, _ in
            el().key(selected ? "selected" : "initial").sizeFull()
        }.scene("chosen") { selected, _ in selected = true }
            .args(["--headless"])
        let args = try ToolingArgs.parseChecked(["--scene", "chosen"])
        func keys(_ output: HeadlessRunner.Output) throws -> [String] {
            let tree = try #require(try JSONSerialization.jsonObject(with: output.treeJSON) as? [String: Any])
            return try #require(tree["elements"] as? [[String: Any]]).compactMap { $0["key"] as? String }
        }
        let main = try HeadlessRunner.run(app, args: args)
        #expect(try keys(main).contains("selected"))
        // The same builder as an explicit window owns its arguments.
        let local = AppWindowSpec.fromApp("local", app).args([])
        let selected = try ToolingArgs.parseChecked(["--window", "local", "--scene", "chosen"])
        let result = try RuneMultiWindow.runHeadless([local.boxed()], args: selected)
        #expect(try keys(result).contains("initial"))
    }
}
