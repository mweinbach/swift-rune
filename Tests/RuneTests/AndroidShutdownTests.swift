import Testing
@testable import Rune

@MainActor
@Suite("Android synchronous shutdown", .serialized)
struct AndroidShutdownTests {
    private final class Log {
        var rows: [String] = []
        func record(_ value: String) {
            #expect(quitting() && quitReason() == .unknown)
            rows.append(value)
        }
    }

    private func app(_ key: String, _ log: Log) -> App<Int> {
        App(title: key, size: Vec2(200, 100), state: 0) { _, _ in el().sizeFull() }
            .onQuit { state, _ in
                state += 1
                log.record("\(key) quit")
            }
            .onQuitCleanup(.seconds(10)) { _, _, _ in log.rows.append("async cleanup") }
            .onClose { state, _ in
                #expect(state == 1)
                log.record("\(key) close")
                return true
            }
    }

    @Test func allPagesQuitThenVisiblePagesCloseTopDownOnlyOnce() {
        let log = Log()
        let stack = AndroidPageStack()
        let root = stack.openPage(.fromApp("root", app("root", log)))
        let hidden = stack.openPage(.fromApp("hidden", app("hidden", log)).keepRunning()
            .options(WindowOptions(visible: false)))
        let top = stack.openPage(.fromApp("top", app("top", log)))
        stack.stepTopFrame()
        #expect(stack.visibleKeys == ["root", "top"])
        #expect(stack.hasLiveKey("hidden") && !hidden.isVisible)
        #expect(!quitting() && quitReason() == nil)
        stack.shutdown()
        stack.shutdown()
        #expect(log.rows == ["root quit", "hidden quit", "top quit", "top close", "root close"])
        #expect(!quitting() && quitReason() == nil)
        #expect(stack.visibleKeys.isEmpty && !stack.hasLiveKey("hidden"))
        #expect(!root.isReady && !top.isReady && !hidden.isReady)
    }

    @Test(arguments: [false, true])
    func retainedActivityOnlyQuitsOnFinalDestroy(abandon: Bool) {
        let log = Log()
        let stack = AndroidPageStack()
        _ = stack.openPage(.fromApp("root", app("root", log)))
        var state = AndroidMachineState(resumed: true)
        func send(_ event: AndroidMachineEvent) {
            let effects = AndroidMachine.step(&state, event: event).array
            if effects.contains(.shutdown) { stack.shutdown() }
        }
        send(.surfaceCreated(widthPx: 100, heightPx: 200, scale: 1, dark: false))
        send(.detachForConfigChange)
        let token = state.retainToken
        #expect(state.detached && token != 0 && log.rows.isEmpty)
        send(.destroyParked(0))
        if abandon {
            send(.destroyParked(token))
        } else {
            send(.reattachActivity)
            send(.destroyParked(token))
            #expect(log.rows.isEmpty)
            send(.destroy)
        }
        send(.destroy)
        #expect(log.rows == ["root quit", "root close"])
    }

    @Test func anEarlierRootDeliveryIsNotRepeatedWhenDestroyDropsTheStack() {
        let log = Log()
        let root = app("main", log)
        let rt = root.makeRuntime(pixelScale: 1)
        let exit = AndroidActivityExit()
        let stack = AndroidPageStack(waker: rt.waker)
        stack.mountActivity(root, root: rt, exit: exit)
        _ = stack.openPage(.fromApp("top", app("top", log)))
        exit.rootQuitDelivered = true
        exit.rootCloseDelivered = true
        stack.shutdown()
        #expect(log.rows == ["top quit", "top close"])
    }

    @Test func embeddedSurfaceShutdownSkipsAsyncCleanupAndRestoresOuterScope() {
        let log = Log()
        let app = app("inline", log)
        let rt = app.makeRuntime(pixelScale: 1)
        let lifecycle = MobileWindowLifecycle<Int>()
        lifecycle.configure(app)
        QuitLifecycle.withScopedQuit(.request(.user)) {
            lifecycle.terminateAndroid(rt, at: 0)
            lifecycle.terminateAndroid(rt, at: 0)
            #expect(!quitting() && quitReason() == .user)
        }
        #expect(log.rows == ["inline quit", "inline close"])
    }
}
