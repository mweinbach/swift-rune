import Foundation
import Testing
@testable import Rune

@Suite("Headless application dispatch", .serialized)
struct HeadlessAppDispatchTests {
    private final class State {
        var files: [[URL]] = []
        var power: [PowerEvent] = []
        var clipboard = 0
        var dialog = false
        var closed = false
    }

    private func app() -> App<State> {
        App(title: "dispatch", size: Vec2(240, 80), state: State()) { state, _ in
            el().sizeFull().key(state.dialog ? "dialog" : "body").bg(.black)
                .child(text("Hamburgefonstiv 12345").color(.white))
        }.gpuBackend(.software)
    }

    private func window(_ app: App<State>, args: ToolingArgs = ToolingArgs()) -> HeadlessHostedWindow<State> {
        let win = HeadlessHostedWindow(spec: .fromApp("main", app), handle: nil, secondary: false,
            config: HeadlessPoolWindowConfig(args: args, selected: true, applyScene: true,
                                              scale: 2, dark: true, wake: HeadlessWakeSignal()))
        _ = win.runtime.frame(at: 0)
        return win
    }

    @Test func timedInspectionRunsTheReadyHookOnceWithoutRealtime() throws {
        var keys: [String] = []
        let args = try ToolingArgs.parseChecked(["--duration", "1", "--inspect-socket", "stdin"])
        #expect(!args.realtime)
        let win = window(app().onReady { keys.append($0.key) }, args: args)
        #expect(win.hasOnReady)
        win.runOnReady()
        win.runOnReady()
        #expect(keys == ["main"])
        #expect(!win.hasOnReady)
    }

    @Test func emptyAndUnhandledEventsDoNotAskForACommit() {
        let win = window(app())
        win.runPower(.willSleep)
        win.runOpenFiles([URL(fileURLWithPath: "/a.txt")])
        win.runClipboardChange()
        #expect(!win.runtime.hasPendingCommit)
        #expect(win.runtime.state.files.isEmpty)
    }

    @Test func typedCallbacksPreserveBatchesAndPowerOrder() {
        let win = window(app().onOpenFiles { state, files, _ in state.files.append(files) }
            .onPower { state, event, _ in state.power.append(event) }
            .onClipboardChange { state, _ in state.clipboard += 1 })
        let a = URL(fileURLWithPath: "/a.txt")
        let b = URL(fileURLWithPath: "/b.txt")
        win.runOpenFiles([])
        #expect(!win.runtime.hasPendingCommit && win.runtime.state.files.isEmpty)
        win.runOpenFiles([b, a])
        win.runOpenFiles([a])
        #expect(win.runtime.hasPendingCommit && win.runtime.state.files == [[b, a], [a]])
        _ = win.runtime.frame(at: 0)
        let events: [PowerEvent] = [.willSleep, .didWake(user: false), .screenLocked,
                                   .screenUnlocked, .didWake(user: true), .sessionInactive, .sessionActive]
        for event in events { win.runPower(event) }
        #expect(win.runtime.hasPendingCommit && win.runtime.state.power == events)
        _ = win.runtime.frame(at: 0)
        win.runClipboardChange()
        win.runClipboardChange()
        #expect(win.runtime.hasPendingCommit && win.runtime.state.clipboard == 2)
    }

    @Test func deferredCloseCommitsConfirmationBeforeAccepting() {
        let win = window(app().onCloseRequest { state, _ in
            if state.dialog { return .close }
            state.dialog = true
            return .defer
        }.onClose { state, _ in state.closed = true; return true })
        win.closeRequested()
        #expect(win.runtime.hasPendingCommit && !win.runtime.state.closed)
        _ = win.runtime.frame(at: 0)
        #expect(win.runtime.find("dialog") != nil)
        win.closeRequested()
        #expect(win.runtime.state.closed)
    }

    @Test func deterministicFontSmoothingHasExplicitCommandLineOverride() throws {
        let on = window(app().fontSmoothing(.on))
        let off = window(app().fontSmoothing(.off))
        let forced = window(app().fontSmoothing(.on), args: try ToolingArgs.parseChecked(["--font-smoothing", "off"]))
        #expect(!on.runtime.textSystem.respectUserFontSmoothing && !off.runtime.textSystem.respectUserFontSmoothing)
        #expect(on.runtime.fontSmoothing == .on)
        #expect(off.runtime.fontSmoothing == .off && forced.runtime.fontSmoothing == .off)
        #if os(macOS)
        let args = try ToolingArgs.parseChecked(["--scale", "2"])
        let enabled = try HeadlessRunner.run(app().fontSmoothing(.on), args: args)
        let disabled = try HeadlessRunner.run(app().fontSmoothing(.off), args: args)
        let overridden = try HeadlessRunner.run(app().fontSmoothing(.on),
                                               args: ToolingArgs.parseChecked(["--scale", "2", "--font-smoothing", "off"]))
        #expect(enabled.finalFrame.rgba != disabled.finalFrame.rgba)
        #expect(overridden.finalFrame.rgba == disabled.finalFrame.rgba)
        #endif
    }
}
