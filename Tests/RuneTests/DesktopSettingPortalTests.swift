#if os(Linux)
import Foundation
import Testing
@testable import Rune

@Suite("DesktopSetting subscriptions")
struct DesktopSettingPortalTests {
    private final class Recorder: @unchecked Sendable {
        private let lock = NSCondition()
        private var values: [String: [DesktopSetting]] = [:]

        func offer(_ key: String, _ value: DesktopSetting) {
            lock.withLock {
                values[key, default: []].append(value)
                lock.broadcast()
            }
        }

        func seen(_ key: String, count: Int = 1) -> [DesktopSetting] {
            lock.lock()
            defer { lock.unlock() }
            let end = Date(timeIntervalSinceNow: 5)
            while (values[key]?.count ?? 0) < count && lock.wait(until: end) {}
            return values[key] ?? []
        }
    }

    @Test func callbacksAreSerializedCoalescedAndSafeToCancelMidBatch() {
        let registry = DesktopSettingsRegistry()
        let recorder = Recorder()
        let entered = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        let blocker = registry.watch(namespace: "group", key: "first") { _ in
            entered.signal()
            _ = released.wait(timeout: .now() + 5)
        }
        let other = registry.watch(namespace: "group", key: "other") { recorder.offer("other", $0) }
        let gone = registry.watch(namespace: "group", key: "gone") { recorder.offer("gone", $0) }
        registry.enqueue(id: blocker.id, value: .bool(true))
        #expect(entered.wait(timeout: .now() + 5) == .success)
        registry.enqueue(id: other.id, value: .int(-5))
        registry.enqueue(id: gone.id, value: .str("hidden"))
        registry.enqueue(id: other.id, value: .int(-4))
        registry.enqueue(id: other.id, value: .int(-4))
        gone.cancel()
        released.signal()
        #expect(recorder.seen("other") == [.int(-4)])
        #expect(recorder.seen("gone", count: 0).isEmpty)
        #expect(registry.activeWatchCount == 2)
        blocker.cancel()
        other.cancel()
        #expect(registry.activeWatchCount == 0)
    }

    @Test func cancellationIsIdempotentAcrossThreads() {
        let recorder = Recorder()
        let drop = DesktopSettingWatch { recorder.offer("drop", .bool(true)) }
        DispatchQueue.concurrentPerform(iterations: 64) { _ in drop.cancel() }
        #expect(recorder.seen("drop") == [.bool(true)])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_SETTINGS_PORTAL"] == "1"))
    func nativeReadsFallbackVariantsSignalsAndCancellation() {
        let log = Recorder()
        let group = "dev.rune.test.settings"
        func watch(_ key: String) -> DesktopSettingWatch {
            PreferencesLeftToApp.withOverride(true) {
                desktopSetting(namespace: group, key: key) { log.offer(key, $0) }
            }
        }
        var live = ["flag", "signed", "unsigned", "real", "legacy", "race"].map(watch)
        defer { for handle in live { handle.cancel() } }
        #expect(log.seen("flag") == [.bool(true)])
        #expect(log.seen("signed") == [.int(-42)])
        #expect(log.seen("unsigned") == [.uint(.max)])
        #expect(log.seen("real") == [.double(1.625)])
        #expect(log.seen("legacy") == [.str("Café 🚀")])
        #expect(log.seen("race") == [.str("latest")])
        live.append(watch("advance"))
        #expect(log.seen("advance") == [.uint(7)])
        #expect(log.seen("flag", count: 2) == [.bool(true), .bool(false)])
        #expect(log.seen("legacy", count: 2) == [.str("Café 🚀"), .str("changed")])
        live.removeFirst().cancel()
        live.append(watch("complete"))
        #expect(log.seen("complete") == [.uint(8)])
        #expect(log.seen("flag") == [.bool(true), .bool(false)])
        #expect(log.seen("race", count: 2) == [.str("latest"), .str("done")])
    }
}
#endif
