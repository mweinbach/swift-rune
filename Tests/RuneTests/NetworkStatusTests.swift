// crates/rune/src/runtime/cx/network_status_tests.rs
import Testing
@testable import Rune

@Suite("Window network status")
struct NetworkStatusTests {
    @Test func invariantsAndUnobservedTransitions() {
        var builds = 0
        let rt = Runtime(state: (), viewport: Vec2(100, 80)) { _, _ in builds += 1; return el() }
        #expect(rt.networkStatus() == .unknown && rt.networkStatus().isOnline)
        #expect(NetworkStatus.onlineWith(.offline) == .unknown)
        #expect(!NetworkStatus.offline.isMetered && NetworkStatus.offline.isOffline)
        #expect(NetworkStatus(expensive: true, kind: .cellular).isMetered)
        #expect(NetworkStatus(constrained: true, kind: .wifi).isMetered)
        _ = rt.frame(at: 0)
        #expect(!rt.wantsNetworkWatch())
        let before = builds
        var dirty = NetworkStatus(expensive: true, constrained: true, kind: .wifi)
        dirty.online = false
        #expect(rt.setNetworkStatus(dirty))
        #expect(rt.networkStatus() == .offline)
        #expect(!rt.setNetworkStatus(.offline))
        #expect(rt.setNetworkStatus(.onlineWith(.wired)))
        _ = rt.frame(at: 0.25)
        #expect(builds == before)
    }

    @Test func memoAndRegionReadsInvalidateOnlyDependentViews() {
        var a = NetworkStatus.offline
        var b = NetworkStatus.offline
        let rt = Runtime(state: 0, viewport: Vec2(100, 80)) { _, cx in
            let first: El<Int> = memo("first", deps: 1) {
                a = cx.networkStatus()
                return el().size(10, 10)
            }
            let second: El<Int> = region("second") {
                b = cx.networkStatus()
                return el().size(10, 10)
            }
            let other: El<Int> = memo("other", deps: 1) { el().size(10, 10) }
            return col().child(first).child(second).child(other)
        }
        _ = rt.frame(at: 0)
        #expect(rt.wantsNetworkWatch() && rt.memo.builds == 3)
        #expect(a == .unknown && b == .unknown)
        rt.update { n, _ in n += 1 }
        _ = rt.frame(at: 0.1)
        #expect(rt.wantsNetworkWatch() && rt.memo.builds == 3)
        #expect(rt.setNetworkStatus(.offline))
        _ = rt.frame(at: 0.2)
        #expect(a == .offline && b == .offline && rt.memo.builds == 5)
        #expect(rt.syncNetworkStatus(.onlineWith(.wifi)))
        _ = rt.frame(at: 0.3)
        #expect(a == .onlineWith(.wifi) && b == a && rt.memo.builds == 7)
        #expect(!rt.setNetworkStatus(.onlineWith(.wifi)))
        _ = rt.frame(at: 0.4)
        #expect(rt.memo.builds == 7)
    }

    @Test func transitionHookFiresAfterARealChangeAndCanReportPanic() {
        var seen = NetworkStatus.unknown
        let rt = App(title: "Network", state: [NetworkStatus]()) { _, cx in
            seen = cx.networkStatus()
            return el()
        }.onNetworkChange { log, status, tx in
            if status.kind == .other { tx.reportPanic("monitor") }
            else { log.append(status) }
        }.headlessRuntime(size: Vec2(200, 100))
        rt.recoverPanics(true)
        #expect(rt.wantsNetworkWatch())
        #expect(rt.syncNetworkStatus(.onlineWith(.wifi)))
        _ = rt.frame(at: 0)
        #expect(rt.state.isEmpty && seen == .onlineWith(.wifi))
        #expect(!rt.setNetworkStatus(.onlineWith(.wifi)))
        let limited = NetworkStatus(constrained: true, kind: .wifi)
        #expect(rt.setNetworkStatus(limited))
        #expect(rt.setNetworkStatus(.offline))
        #expect(!rt.setNetworkStatus(.offline))
        _ = rt.frame(at: 0.2)
        #expect(rt.state == [limited, .offline])
        #expect(seen == .offline)
        #expect(rt.setNetworkStatus(.onlineWith(.other)))
        #expect(rt.panicReport?.phase == .handler)
        #expect(rt.networkStatus().kind == .other)
    }

    @Test func sharedWindowHooksUseTheirOwnEnvironment() {
        var app = App(title: "Window", state: [String]()) { _, _ in el() }
        app.sharedWindow(SharedWindowSpec("other", title: "Other", size: Vec2(80, 120)) { _, _ in el() }
            .onNetworkChange { log, _, tx in log.append(tx.windowKey ?? "unknown") }
            .onBackGesture { log, _, tx in log.append(tx.windowKey ?? "unknown"); return true })
        let primary = app.headlessRuntime(env: Env(scale: 1))
        _ = primary.frame(at: 0)
        let seen = primary.withWindow("other") { child in
            _ = child.frame(at: 0)
            #expect(child.setNetworkStatus(.offline))
            #expect(child.handleBackGesture(.committed))
            return child.networkStatus()
        }
        #expect(seen == .offline && primary.networkStatus() == .unknown)
        #expect(primary.state == ["other", "other"])
    }
}
