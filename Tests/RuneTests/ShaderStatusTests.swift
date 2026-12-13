// crates/rune/src/runtime/cx/shader_status_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Shader status observations")
struct ShaderStatusTests {
    private final class Wakes: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    @Test func inspectionDoesNotSubscribeAndHashesIncludeEntrypoints() {
        let rt = Runtime(state: 0, viewport: Vec2(60, 40)) { _, _ in el().sizeFull() }
        let spec = ShaderSpec("body")
        let other = ShaderSpec("body", entryPoint: "other")
        let wakes = Wakes()
        _ = rt.frame(at: 0)
        rt.waker.setCallback { wakes.increment() }
        #expect(rt.shaderStatus(spec).isPending)
        rt.setShaderStatus(spec, .ready)
        rt.setShaderStatus(other, .failed)
        #expect(rt.shaderStatus(other).isFailed && !rt.isShaderReady(other))
        #expect(rt.isShaderReady(ShaderSpec("body")))
        #expect(!rt.needsCommit && wakes.value == 0)
        rt.clearShaderStatuses()
        #expect(rt.shaderStatus(spec).isPending && rt.shaderStatus(other).isPending)
        #expect(!rt.needsCommit && wakes.value == 0)
    }

    @Test func aWatchedChangeWakesExactlyOnceAndUnmountingDropsTheWatch() {
        let spec = ShaderSpec("watched")
        var observed: ShaderStatus?
        let rt = Runtime(state: true, viewport: Vec2(60, 40)) { show, cx in
            observed = show ? cx.shaderStatus(spec) : nil
            return el().sizeFull()
        }
        _ = rt.frame(at: 0)
        #expect(observed == .pending)
        let wakes = Wakes()
        rt.waker.setCallback { wakes.increment() }
        rt.setShaderStatus(ShaderSpec("other"), .failed)
        rt.setShaderStatus(spec, .pending)
        #expect(!rt.needsCommit && wakes.value == 0)
        rt.setShaderStatus(spec, .ready)
        rt.setShaderStatus(spec, .ready)
        #expect(rt.needsCommit && wakes.value == 1)
        _ = rt.frame(at: 0.1)
        #expect(observed == .ready)
        rt.setShaderStatus(spec, .pending)
        _ = rt.frame(at: 0.2)
        #expect(observed == .pending)
        rt.update { show, _ in show = false }
        _ = rt.frame(at: 0.3)
        let before = wakes.value
        rt.setShaderStatus(spec, .failed)
        #expect(observed == nil && wakes.value == before && !rt.needsCommit)
        #expect(rt.shaderStatus(spec).isFailed)
        rt.syncShaderStatusesFrom { requests, _ in #expect(requests.isEmpty) }
    }

    @Test func memoAndRegionWatchEachHashOnceAcrossSkippedBuildsAndDeviceLoss() {
        let a = ShaderSpec("a"), b = ShaderSpec("b")
        var ready = false, status = ShaderStatus.failed
        let rt = Runtime(state: 0, viewport: Vec2(70, 50)) { _, cx in
            let first: El<Int> = memo("a", deps: 1) {
                ready = cx.isShaderReady(a)
                _ = cx.shaderStatus(a)
                return el().size(10, 10)
            }
            let second: El<Int> = region("b") {
                status = cx.shaderStatus(b)
                return el().size(10, 10)
            }
            let other: El<Int> = memo("other", deps: 1) { el().size(10, 10) }
            return col().child(first).child(second).child(other)
        }
        _ = rt.frame(at: 0)
        rt.update { value, _ in value += 1 }
        _ = rt.frame(at: 0.1)
        #expect(!ready && status == .pending && rt.memo.builds == 3)
        var hashes: [UInt64] = []
        let changed = rt.syncShaderStatusesFrom { watched, report in
            hashes = watched
            report(a.contentHash, .ready)
            report(b.contentHash, .pending)
        }
        #expect(changed && hashes == [a.contentHash, b.contentHash])
        _ = rt.frame(at: 0.2)
        #expect(ready && status == .pending && rt.memo.builds == 4)
        rt.setShaderStatus(b, .failed)
        _ = rt.frame(at: 0.3)
        #expect(ready && status == .failed && rt.memo.builds == 5)
        let reset = rt.resetShaderStatuses()
        #expect(reset && rt.needsCommit)
        _ = rt.frame(at: 0.4)
        #expect(!ready && status == .pending && rt.memo.builds == 7)
        let again = rt.resetShaderStatuses()
        #expect(!again && !rt.needsCommit)
    }
}
