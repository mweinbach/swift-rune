// crates/rune/src/open_url/scheme_tests.rs
import Testing
@testable import Rune

@Suite("URL scheme requests on an app's UI queue")
struct UrlSchemeRequestTests {
    private func window() -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(100, 100)) { _, _ in el() }
    }

    private func succeeded(_ result: Result<Void, UrlSchemeError>?) -> Bool {
        if case .success = result { return true }
        return false
    }

    @Test func validSchemesWaitForTheirOwnWindowWithoutForcingCommit() {
        let a = AppHandle<Void>(), b = AppHandle<Void>()
        let first = window(), other = window()
        _ = first.renderFrame(at: 0)
        let commit = first.commitCount
        let reply = a.registerUrlScheme("Rork-Companion")
        let next = a.registerUrlScheme("MyApp+x.y-1")
        let last = b.registerUrlScheme("Companion")
        #expect(!reply.isDone && !next.isDone && !last.isDone)
        #expect(first.takeUrlSchemeRequests().isEmpty)
        _ = a.shared.applyStateUpdates(to: first, at: 1)
        #expect(succeeded(reply.outcome) && succeeded(next.outcome))
        #expect(first.takeUrlSchemeRequests() == ["rork-companion", "myapp+x.y-1"])
        #expect(first.takeUrlSchemeRequests().isEmpty)
        #expect(other.takeUrlSchemeRequests().isEmpty)
        #expect(!last.isDone)
        _ = b.shared.applyStateUpdates(to: other, at: 1)
        #expect(succeeded(last.outcome))
        #expect(other.takeUrlSchemeRequests() == ["companion"])
        _ = first.renderFrame(at: 1)
        #expect(first.commitCount == commit)
        reply.resolve(.failure(.failed("late reply")))
        #expect(succeeded(reply.outcome))
    }

    @Test func malformedRequestsFailSynchronouslyAndNeverReachTheHost() {
        let app = AppHandle<Void>()
        let limit = String(repeating: "a", count: 256)
        for invalid in ["", "1app", "-app", "my app", "myapp:", "myapp://", "my/app", "my_app", "ü", limit + "a"] {
            let registration = app.registerUrlScheme(invalid)
            guard case .failure(.invalid) = registration.outcome else {
                Issue.record("invalid scheme accepted: \(invalid)")
                continue
            }
        }
        #expect(app.shared.drain().orderedUpdates.isEmpty)
        let accepted = app.registerUrlScheme(limit)
        let rt = window()
        _ = app.shared.applyStateUpdates(to: rt, at: 0)
        #expect(succeeded(accepted.outcome))
        #expect(rt.takeUrlSchemeRequests() == [limit])
    }

    @Test func releasingAQueuedRequestResolvesItEvenIfTheWindowNeverOpened() {
        let app = AppHandle<Void>()
        let dropped = app.registerUrlScheme("waiting")
        #expect(!dropped.isDone)
        _ = app.shared.take()
        guard case .failure(.failed(let reason)) = dropped.outcome else {
            Issue.record("discarded claim never answered")
            return
        }
        #expect(reason == "the app ended before the request ran")
        let pending = app.registerUrlScheme("later")
        app.shared.closeHost()
        #expect(pending.isDone)
        #expect(app.registerUrlScheme("closed").isDone)
    }

    #if !os(WASI)
    @Test func syntheticInputCannotClaimASystemScheme() {
        let app = AppHandle<Void>()
        let rt = window()
        rt.urlOpener.headless = false
        let claim = app.registerUrlScheme("offscreen")
        OffscreenScope.suppressDialogs { _ = app.shared.applyStateUpdates(to: rt, at: 0) }
        #expect(succeeded(claim.outcome))
        #expect(rt.takeUrlSchemeRequests() == ["offscreen"])
    }

    #endif

    #if !os(macOS) && !os(Windows)
    @Test func unsupportedLiveHostsReplyWithoutRecordingHeadlessClaims() {
        let app = AppHandle<Void>()
        let rt = window()
        rt.urlOpener.headless = false
        let claim = app.registerUrlScheme("myapp")
        _ = app.shared.applyStateUpdates(to: rt, at: 0)
        guard case .failure(.unsupported) = claim.outcome else {
            Issue.record("live request did not report unsupported")
            return
        }
        #expect(rt.takeUrlSchemeRequests().isEmpty)
    }
    #endif

    @Test func aSingleReplyResumesEveryWaiterAndLateReaders() async {
        let handle = RegisterUrlScheme(scheme: "pending")
        let count = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    if case .success = await handle.wait() { return 1 }
                    return 0
                }
            }
            await Task.yield()
            handle.resolve(.success(()))
            handle.resolve(.failure(.invalid))
            var count = 0
            for await n in group { count += n }
            return count
        }
        #expect(count == 32)
        let late = await handle.wait(pollIntervalNanoseconds: 0)
        #expect(succeeded(late))
    }
}
