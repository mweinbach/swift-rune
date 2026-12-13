import Foundation
import Testing
@testable import Rune

@Suite("Headless window activation", .serialized)
struct HeadlessWindowFocusTests {
    private let desktop = VirtualDesktop.single(scale: 1)
    private final class Log {
        var app: [Bool] = []
        var element: [Bool] = []
        var presses: [PressActivation?] = []
        var vertices: [Vec2] = []
    }

    private func application(_ state: Log, shown: Bool = true) -> App<Log> {
        App(title: "canvas", size: Vec2(200, 120), state: state) { _, _ in
            el().key("canvas").size(200, 120)
                .onWindowFocus { state, focused, _ in state.element.append(focused) }
                .onDrag { (state: inout Log, drag: Drag, tx: inout Tx) in
                    if drag.phase == .down { state.presses.append(tx.pressActivation()) }
                    if drag.phase == .up && tx.pressActivation() != .activating {
                        state.vertices.append(drag.window)
                    }
                }
        }.onFocus { state, focused, _ in state.app.append(focused) }
            .windowOptions(WindowOptions(visible: shown))
    }

    private func pool(_ app: App<Log>, args: ToolingArgs = ToolingArgs()) -> HeadlessWindowPool {
        let wake = HeadlessWakeSignal()
        let window = HeadlessHostedWindow(spec: .fromApp("main", app), handle: nil, secondary: false,
            config: HeadlessPoolWindowConfig(args: args, selected: true, applyScene: true,
                                             scale: 1, dark: true, wake: wake))
        return HeadlessWindowPool(windows: [window], args: args, desktop: desktop, scale: 1, dark: true, wake: wake)
    }

    private func step(_ host: HeadlessWindowPool, at t: Double) {
        _ = host.drainAll(args: ToolingArgs(), desktop: desktop, t: t, currentFrame: nil)
        for win in host.windows { win.step(dt: 0.01, desktop: desktop, realT: t) }
    }

    @Test func initialFocusAndPressActivationAreNotRepeated() {
        let log = Log()
        let host = pool(application(log))
        let win = host.windows[0]
        step(host, at: 0)
        #expect(host.active == 0 && log.app == [true] && log.element == [true])
        func click(_ x: Float, _ y: Float) {
            let pt = Vec2(x, y)
            for action in [ScriptStep.Action.down(.primary, .none), .up(.primary, .none)] {
                win.scriptInput(ScriptStep(t: 0, position: .xy(x, y), action: action), at: pt, scale: 1)
            }
        }
        click(40, 30)
        click(80, 50)
        click(110, 70)
        win.scriptInput(ScriptStep(t: 0, position: .relative(0, 0), action: .windowFocus(false)), at: .zero, scale: 1)
        click(20, 20)
        win.scriptInput(ScriptStep(t: 0, position: .relative(0, 0), action: .windowFocus(true)), at: .zero, scale: 1)
        click(50, 40)
        click(90, 60)
        #expect(log.app == [true, false, true])
        #expect(log.element == log.app)
        #expect(log.presses == [.unknown, .ordinary, .ordinary, .activating, .unknown, .ordinary])
        #expect(log.vertices == [Vec2(40, 30), Vec2(80, 50), Vec2(110, 70), Vec2(50, 40), Vec2(90, 60)])
    }

    @Test func hiddenWindowReceivesFocusOnShowAndReshow() throws {
        let log = Log()
        let app = application(log, shown: false)
        let host = pool(app)
        let window = try #require(host.windows[0] as? HeadlessHostedWindow<Log>)
        #expect(host.active == nil && !window.runtime.windowFocused && log.app.isEmpty)
        app.handle().show()
        step(host, at: 0.1)
        #expect(host.active == 0 && window.runtime.windowFocused && log.app == [true])
        app.handle().hide()
        step(host, at: 0.2)
        #expect(host.active == nil && !window.runtime.windowFocused)
        app.handle().show()
        step(host, at: 0.3)
        #expect(log.app == [true, false, true] && log.element == log.app)
    }

    @Test func listingSkipsFocusAndStartupChoosesTargetBeforeDispatch() {
        let listing = Log()
        let listingHost = pool(application(listing), args: ToolingArgs.parse(["--list-windows"]))
        step(listingHost, at: 0)
        #expect(listing.app.isEmpty && listing.element.isEmpty)

        RuneMultiWindow.withOpenedScope {
            let main = Log(), popup = Log()
            _ = RuneMultiWindow.openWindow(.fromApp("popup", application(popup)))
            let launched = pool(application(main), args: ToolingArgs.parse(["--window", "popup"]))
            step(launched, at: 0)
            #expect(launched.capture == 1 && launched.active == 1)
            #expect(main.app.isEmpty && main.element.isEmpty)
            #expect(popup.app == [true] && popup.element == [true])
        }
    }

    @Test func selectedDesktopWindowAvoidsSpuriousFocusOnTopmostSibling() throws {
        let chosen = Log(), inactive = Log()
        let left = DesktopWindow(key: "chosen", app: application(chosen), scale: 1)
        let right = DesktopWindow(key: "inactive", app: application(inactive), scale: 1)
        let args = try ToolingArgs.parseChecked(["--force-cpu", "--window", "chosen", "--scale", "1"])
        let screen = try VirtualDesktop.fromScript(object: nil, scale: 1, size: (200, 120))
        _ = try VirtualDesk.runHeadlessDesktop(
            members: [left, right], args: args, options: RunOptions(), desktop: screen,
            backdropRGBA: Array(repeating: 0, count: 200 * 120 * 4), width: 200, height: 120)
        #expect(left.runtime.windowFocused && !right.runtime.windowFocused)
        #expect(chosen.app == [true] && chosen.element == [true])
        #expect(inactive.app.isEmpty && inactive.element.isEmpty)
    }

    @Test func realtimeScriptClicksUseTheFocusedActivationState() throws {
        let log = Log()
        var args = try ToolingArgs.parseChecked([
            "--force-cpu", "--realtime", "--duration", "0.1", "--fps", "60", "--scale", "1"
        ])
        args.scriptArg = """
        [{"t":0.01,"type":"tap","hold":0.02,"x":30,"y":20},
         {"t":0.05,"type":"tap","hold":0.02,"x":90,"y":50}]
        """
        _ = try HeadlessRunner.run(application(log), args: args)
        #expect(log.app == [true] && log.element == [true])
        #expect(log.presses == [.unknown, .ordinary])
        #expect(log.vertices == [Vec2(30, 20), Vec2(90, 50)])
    }

    @Test func secondClickDuringAnActiveDragStillHasOrdinaryActivation() throws {
        // The 80 ms default tap hold overlaps the second pointer-down. The
        // previous drag ends at the new pointer position before that down.
        let log = Log()
        var args = try ToolingArgs.parseChecked([
            "--force-cpu", "--realtime", "--at", "0.14", "--fps", "30", "--scale", "1"
        ])
        args.scriptArg = """
        [{"t":0.02,"type":"tap","x":40,"y":30},
         {"t":0.08,"type":"tap","x":90,"y":60}]
        """
        _ = try HeadlessRunner.run(application(log), args: args)
        #expect(log.app == [true] && log.element == [true])
        #expect(log.presses == [.unknown, .ordinary])
        #expect(log.vertices == [Vec2(90, 60), Vec2(90, 60)])
    }
}
