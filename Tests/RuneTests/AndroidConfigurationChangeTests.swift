import Testing
@testable import Rune

@Suite("Android configuration recreation") @MainActor
struct AndroidConfigurationChangeTests {
    private let surface = AndroidMachineEvent.surfaceCreated(widthPx: 640, heightPx: 960, scale: 2, dark: false)

    @Test func detachFromActiveFinishesImeAndSuppressesStaleCallbacks() {
        var state = AndroidMachineState(publishesLifecycle: true)
        func step(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
            AndroidMachine.step(&state, event: event).array
        }
        _ = step(.started)
        _ = step(.resumed)
        _ = step(surface)
        _ = step(.frame)
        let editor = AndroidEditorConfig(inputType: 1, imeOptions: 6)
        _ = step(.frameDone(animating: true, editor: editor))
        #expect(step(.detachForConfigChange) == [
            .cancelFrame, .finishComposition, .setIme(editor: nil, restart: true),
            .setActive(false), .setVisible(false), .detachSurface, .detachHost
        ])
        let token = state.retainToken
        #expect(state.inactiveHost && !state.destroyed && token != 0 && !state.canDraw)
        #expect(state.pendingWake && !state.started && !state.resumed && !state.isAttached)
        let parked = state
        let stale: [AndroidMachineEvent] = [
            .detachForConfigChange, .started, .resumed, surface, .frame,
            .frameDone(animating: true, editor: editor), .trimMemory(80), .backPressed,
            .insetsChanged(safeAreaPx: .one, keyboardPx: 120, scale: 1),
            .darkModeChanged(true), .destroyParked(token &+ 1), .destroyParked(0)
        ]
        for event in stale {
            #expect(step(event).isEmpty)
            #expect(state == parked)
        }
        state.pendingWake = false
        #expect(step(.wake).isEmpty)
        #expect(state.pendingWake)
        #expect(step(.reattachActivity).isEmpty)
        #expect(!state.inactiveHost && state.retainToken == 0 && state.pendingWake)
        #expect(step(.destroyParked(token)).isEmpty)
        _ = step(.started)
        _ = step(surface)
        #expect(step(.resumed).contains(.scheduleFrame))
        #expect(state.canDraw)
    }

    @Test func lateWatchdogCannotDestroyANewerGeneration() {
        let host = AndroidHostCoordinator()
        host.handle(.started)
        host.handle(.resumed)
        host.handle(surface)
        host.handle(.detachForConfigChange)
        let first = host.machineState.retainToken
        host.handle(.reattachActivity)
        host.handle(.detachForConfigChange)
        let second = host.machineState.retainToken
        #expect(first != second && second != 0)
        #expect(host.handle(.destroyParked(first)).isEmpty)
        #expect(host.machineState.detached && !host.didShutdown)
        #expect(host.handle(.destroyParked(second)) == [.shutdown])
        #expect(host.didShutdown && host.machineState.destroyed && !host.machineState.detached)
        #expect(host.handle(.destroy).isEmpty)
        #expect(host.handle(.reattachActivity).isEmpty)
    }

    @Test func rapidRecreationPreservesTypedPagesAndRefreshesViewport() throws {
        struct Draft { var field = TextEdit("hello 🌍") }
        let host = AndroidHostCoordinator()
        let pages = host.pages
        let root = App(title: "root", size: Vec2(320, 480), state: 21) { _, _ in el().sizeFull() }
        let editor = App(title: "edit", size: Vec2(320, 480), state: Draft()) { _, _ in
            textInput(key: "field", \Draft.field).size(150, 40)
        }
        pages.openPage(.fromApp("root", root))
        let first = try #require(pages.topPage as? AndroidTypedPage<Int>)
        pages.openPage(AppWindowSpec.fromApp("editor", editor).excludeFromCapture(true))
        host.handle(.started)
        host.handle(.resumed)
        host.handle(surface)
        _ = pages.stepTopFrame()
        let page = try #require(pages.topPage as? AndroidTypedPage<Draft>)
        let rt = try #require(page.underlyingRuntime)
        rt.update { state, tx in
            state.field = TextEdit("edited")
            tx.focus("field")
        }
        _ = pages.stepTopFrame()
        #expect(rt.focusedPath != nil)
        for width in [UInt32(1440), 1080] {
            host.handle(.detachForConfigChange)
            #expect(!host.handleBack() && !host.didShutdown)
            #expect(pages.depth == 2 && host.takeExcludeFromCaptureSync() == nil)
            host.handle(.reattachActivity)
            host.handle(.started)
            host.handle(.resumed)
            host.handle(.surfaceCreated(widthPx: width, heightPx: 900, scale: 3, dark: true))
            #expect(host.takeExcludeFromCaptureSync() == true)
            _ = pages.stepTopFrame()
            #expect(page.underlyingRuntime === rt && rt.state.field.text == "edited")
            #expect(rt.focusedPath != nil && rt.systemDark)
            #expect(rt.viewport == Vec2(Float(width) / 3, 300))
            #expect(first.underlyingRuntime?.state == 21)
        }
        #expect(host.handle(.destroy).last == .shutdown)
        #expect(host.didShutdown && pages.depth == 0)
    }

    @Test func claimedSessionsCannotBeReusedOrOverwritten() {
        let parked = AndroidRetainedHosts<AndroidHostCoordinator>()
        let a = AndroidHostCoordinator(), b = AndroidHostCoordinator()
        #expect(!parked.park(a, token: 0))
        #expect(parked.park(a, token: 1))
        #expect(!parked.park(b, token: 1))
        #expect(parked.park(b, token: 2))
        #expect(parked.take(1) === a)
        #expect(parked.take(1) == nil)
        #expect(parked.take(2) === b)
        a.handle(.destroy)
        b.handle(.destroy)
    }
}
