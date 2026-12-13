import Foundation
import Testing
@testable import Rune

@Suite("Android predictive back and connectivity") @MainActor
struct AndroidPredictiveBackTests {
    @Test func rawEventsRespectScaleClampAndCancelExactlyOnce() throws {
        var state = AndroidMachineState()
        func step(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
            AndroidMachine.step(&state, event: event).array
        }
        _ = step(.surfaceCreated(widthPx: 600, heightPx: 1200, scale: 3, dark: false))
        _ = step(.resumed)
        let start = try #require(AndroidRawBackGesture.fromView("backStarted", edge: 1,
                                                              data: Data(#"{"touchY":300}"#.utf8)))
        #expect(step(.backGesture(start)) == [.dispatchBackGesture(.started(touchY: 100, edge: .right))])
        #expect(state.backGestureActive)
        let nan = AndroidRawBackGesture.progressed(progress: .nan, touchYPx: .nan, swipeEdge: 1)
        #expect(step(.backGesture(nan)).isEmpty)
        let high = AndroidRawBackGesture.progressed(progress: 1.1, touchYPx: .infinity, swipeEdge: 5)
        #expect(step(.backGesture(high)) == [.dispatchBackGesture(.progressed(progress: 1, touchY: 0, edge: .left))])
        let low = AndroidRawBackGesture.progressed(progress: -2, touchYPx: 91, swipeEdge: 1)
        #expect(AndroidMachine.translateRawBackGesture(low, scale: .nan) ==
                .progressed(progress: 0, touchY: 91, edge: .right))
        #expect(step(.paused).contains(.dispatchBackGesture(.cancelled)))
        #expect(!state.backGestureActive)
        #expect(!step(.paused).contains(.dispatchBackGesture(.cancelled)))
        _ = step(.resumed)
        _ = step(.backGesture(start))
        #expect(step(.backGesture(.committed)) == [.dispatchBackGesture(.committed)])
        #expect(!state.backGestureActive)
        _ = step(.backGesture(start))
        #expect(step(.destroy).contains(.dispatchBackGesture(.cancelled)))
        #expect(!state.backGestureActive)
    }

    @Test func topPageOwnsPreviewAndUnconsumedCommitPops() throws {
        let host = AndroidHostCoordinator()
        defer { _ = host.handle(.destroy) }
        let root = App(title: "main", size: Vec2(240, 120), state: 0) { _, _ in el().sizeFull() }
        host.pages.openPage(.fromApp("main", root))
        host.pages.stepTopFrame()
        #expect(!host.pages.hasBackGestureHandler())
        #expect(host.takeBackGestureInterceptSync() == nil)

        let detail = App(title: "detail", size: Vec2(240, 120), state: [BackGestureEvent]()) { _, _ in
            el().sizeFull()
        }.onBackGesture { events, event, _ in
            events.append(event)
            return !event.isCommit || events.filter(\.isCommit).count == 1
        }
        host.pages.openPage(.fromApp("detail", detail))
        #expect(host.takeBackGestureInterceptSync() == true)
        #expect(host.takeBackGestureInterceptSync() == nil)
        let page = try #require(host.pages.topPage as? AndroidTypedPage<[BackGestureEvent]>)
        #expect(host.handleBackGesture(.started(touchYPx: 8, swipeEdge: 0)))
        #expect(host.handleBackGesture(.progressed(progress: 0.7, touchYPx: 9, swipeEdge: 0)))
        #expect(host.handleBackGesture(.cancelled))
        #expect(!host.handleBackGesture(.progressed(progress: .nan, touchYPx: 0, swipeEdge: 0)))
        #expect(page.underlyingRuntime?.state.count == 3)
        #expect(host.handleBack())
        #expect(host.pages.visibleKeys == ["main", "detail"])
        #expect(host.handleBackGesture(.committed))
        #expect(host.pages.visibleKeys == ["main"])
        #expect(host.takeBackGestureInterceptSync() == false)
        #expect(!host.handleBack())
    }

    @Test func rootHandlerCanOptInBeforeFirstFrame() throws {
        let host = AndroidHostCoordinator()
        defer { _ = host.handle(.destroy) }
        let app = App(title: "root", size: Vec2(240, 120), state: false) { _, _ in el().sizeFull() }
            .onBackGesture { state, event, _ in state = event.isCommit; return true }
        host.pages.setInitial([AppWindowSpec.fromApp("main", app).boxed()])
        #expect(host.pages.hasBackGestureHandler())
        #expect(host.handleBack())
        let page = try #require(host.pages.topPage as? AndroidTypedPage<Bool>)
        #expect(page.underlyingRuntime?.state == true)
    }

    @Test func networkChangesCoalesceAndReachNewPages() throws {
        let host = AndroidHostCoordinator()
        defer { _ = host.handle(.destroy) }
        let cellular = NetworkStatus(online: true, expensive: true, constrained: true, kind: .cellular)
        #expect(AndroidNetwork.fromView(kind: 3, data: Data(
            #"{"online":true,"expensive":true,"constrained":true}"#.utf8)) == cellular)
        #expect(AndroidNetwork.status(4, online: false, expensive: true, constrained: true) == .offline)
        #expect(AndroidNetwork.status(4, online: true, expensive: false, constrained: false).kind == .wired)
        #expect(AndroidNetwork.status(2, online: true, expensive: false, constrained: false).kind == .wifi)
        #expect(AndroidNetwork.status(5, online: true, expensive: false, constrained: false).kind == .other)
        #expect(AndroidNetwork.fromView(kind: 1, data: Data()) == nil)

        let app = App(title: "main", size: Vec2(240, 120), state: [NetworkStatus]()) { _, _ in el().sizeFull() }
            .onNetworkChange { state, status, _ in state.append(status) }
        host.pages.openPage(.fromApp("main", app))
        let page = try #require(host.pages.topPage as? AndroidTypedPage<[NetworkStatus]>)
        #expect(host.handle(.networkStatusChanged(cellular)).contains(.setNetworkStatus(cellular)))
        #expect(host.handle(.networkStatusChanged(cellular)).isEmpty)
        #expect(page.underlyingRuntime?.state == [cellular])
        host.pages.openPage(.fromApp("info", app))
        let info = try #require(host.pages.topPage as? AndroidTypedPage<[NetworkStatus]>)
        #expect(info.underlyingRuntime?.networkStatus() == cellular)
        _ = host.handle(.networkStatusChanged(.offline))
        #expect(info.underlyingRuntime?.state == [cellular, .offline])
        #expect(page.underlyingRuntime?.state == [cellular])
        #expect(host.handleBack())
        #expect(page.underlyingRuntime?.state == [cellular, .offline])
    }
}
