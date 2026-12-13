import Foundation
import Testing
#if canImport(Dispatch)
import Dispatch
#endif
@testable import Rune

@Suite("Process-wide sleep inhibition")
struct KeepAwakeGuardTests {
    @Test func levelsAndErrorKinds() {
        var counts = KeepAwake.DualRefCountState()
        func step(_ event: KeepAwake.DualRefCountEvent) -> KeepAwake.EffectiveLevel? {
            KeepAwake.stepDualRefCount(state: &counts, event: event)
        }
        #expect(step(.release(.display)) == nil)
        #expect(step(.acquire(.system)) == .system)
        #expect(step(.acquire(.system)) == nil)
        #expect(step(.acquire(.display)) == .display)
        #expect(step(.acquire(.display)) == nil)
        #expect(step(.release(.system)) == nil)
        #expect(step(.release(.display)) == nil)
        #expect(step(.release(.display)) == .system)
        #expect(counts.level.executionState == 0x8000_0001)
        #expect(step(.acquire(.display)) == .display)
        #expect(step(.acquireFailed(.display)) == nil)
        #expect(counts.displayCount == 0 && counts.systemCount == 1)
        #expect(step(.release(.system)) == KeepAwake.EffectiveLevel.none)
        #expect(counts.isIdle && counts.level.executionState == 0x8000_0000)
        #expect(KeepAwake.EffectiveLevel.display.executionState == 0x8000_0003)
        #expect(KeepAwakeScope.system.assertionType == "PreventUserIdleSystemSleep")
        #expect(KeepAwakeScope.display.assertionType == "PreventUserIdleDisplaySleep")
        #expect(KeepAwakeScope.system.assertionName(" \n") == "Rune keep system awake")
        #expect(KeepAwakeScope.display.assertionName("") == "Rune keep awake")
        #expect(KeepAwakeScope.display.assertionName("  Slide show \t") == "Slide show")
        #expect(KeepAwakeError.unsupported("test").kind == .unsupported)
        #expect(KeepAwakeError.unsupported("test").description == "keep_awake unsupported: test")
        #expect(KeepAwakeError.failed("test").description == "keep_awake failed: test")
        #expect(KeepAwakeError("legacy").message == "legacy")
        #expect(keepAwakeSupported(.system) == keepAwakeSupported(.display))
        if !keepAwakeSupported(.system) {
            do {
                _ = try KeepAwakeGuard.system("unsupported")
                Issue.record("Unexpected system hold on unsupported target")
            } catch {
                #expect(error.kind == .unsupported)
            }
        }
    }

    #if canImport(Dispatch)
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        private var ids: Set<UInt64> = []
        private var failures = 0
        var entries: [String] { lock.withLock { log } }
        var threads: Set<UInt64> { lock.withLock { ids } }
        func failNext(_ n: Int) { lock.withLock { failures = n } }

        @discardableResult
        func record(_ entry: String) -> Bool {
            lock.withLock {
                log.append(entry)
                ids.insert(Win32ExecutionStateHolds.currentThreadID())
                if failures > 0 { failures -= 1; return false }
                return true
            }
        }
    }

    @Test func exactlyOneReleaseEvenIfSeveralThreadsDropTheSameGuard() {
        let events = Recorder()
        let hold = KeepAwakeGuard(.system) { events.record("released") }
        #expect(hold.scope == .system && hold.isActive)
        DispatchQueue.concurrentPerform(iterations: 200) { _ in hold.release() }
        #expect(!hold.isActive)
        #expect(events.entries == ["released"])
        do {
            let other = KeepAwakeGuard(.display) { events.record("deinit") }
            #expect(other.isActive)
        }
        #expect(events.entries == ["released", "deinit"])
    }

    #if os(Windows) || (DEBUG && (os(macOS) || os(Linux)))
    @Test func executionStateUsesOneThreadAndSurvivesFailedUpgradesAndReleaseRetries() throws {
        let events = Recorder()
        let worker = Win32KeepAwakeWorker { events.record(String($0, radix: 16)) ? 1 : 0 }
        let background = try worker.acquire(.system)
        events.failNext(1)
        #expect(throws: KeepAwakeError.failed("SetThreadExecutionState failed")) {
            try worker.acquire(.display)
        }
        #expect(worker.counts.level == .system)
        let display = try worker.acquire(.display)
        let second = try worker.acquire(.display)
        events.failNext(2)
        DispatchQueue.concurrentPerform(iterations: 32) { i in
            if i.isMultiple(of: 2) { display.release() } else { second.release() }
        }
        #expect(worker.counts.level == .system)
        background.release()
        #expect(worker.counts.isIdle)
        #expect(events.entries == ["80000001", "80000003", "80000003",
                                   "80000001", "80000001", "80000001", "80000000"])
        #expect(events.threads.count == 1)
        #expect(!events.threads.contains(Win32ExecutionStateHolds.currentThreadID()))
    }
    #endif

    #if os(Linux) && canImport(CRuneLinux)
    @Test func systemAndDisplayWorkersResolveIndependently() throws {
        let events = Recorder()
        let started = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let service = LinuxSleepInhibitor.Transport(acquire: { scope, app, reason in
            events.record("\(app)/\(reason)")
            if scope == .system { started.signal(); proceed.wait() }
            return OpaquePointer(bitPattern: scope == .system ? 1 : 2)
        }, release: { events.record("released \(Int(bitPattern: $0))") })
        let system = LinuxSleepInhibitor(.system, transport: service)
        let display = LinuxSleepInhibitor(.display, transport: service)
        let first = system.acquire(app: " \t", reason: " ")
        defer { proceed.signal() }
        try #require(started.wait(timeout: .now() + 5) == .success)
        let second = system.acquire(app: "ignored", reason: "still running")
        let screen = display.acquire(app: " Show ", reason: " Presentation  ")
        display.waitUntilIdle()
        #expect(system.count == 2 && display.count == 1)
        screen.release()
        display.waitUntilIdle()
        #expect(events.entries == ["rune/Keeping system awake", "Show/Presentation", "released 2"])
        first.release()
        #expect(system.count == 1 && display.count == 0)
        second.release()
        #expect(system.count == 0)
        proceed.signal()
        system.waitUntilIdle()
        #expect(events.entries.last == "released 1")
    }

    @Test func failedDesktopServiceRetriesOnTheNextAcquisition() {
        let events = Recorder()
        events.failNext(1)
        let owner = LinuxSleepInhibitor(.display, transport: .init(acquire: { _, app, reason in
            events.record("\(app)/\(reason)") ? OpaquePointer(bitPattern: 1) : nil
        }, release: { _ in events.record("release") }))
        for _ in 0..<2 {
            let guard1 = owner.acquire(app: "", reason: "")
            owner.waitUntilIdle()
            guard1.release()
            owner.waitUntilIdle()
        }
        #expect(events.entries == ["rune/Keeping display awake", "rune/Keeping display awake", "release"])
    }

    // Invoked by Tests/Support/LinuxKeepAwake/test.py on isolated mock buses.
    @Test func nativeGuardTransport() throws {
        guard ProcessInfo.processInfo.environment["RUNE_TEST_SLEEP_BUS"] == "1" else { return }
        let system = LinuxSleepInhibitor.shared(.system), display = LinuxSleepInhibitor.shared(.display)
        let build = try KeepAwakeGuard.system("  Background build ")
        let index = try KeepAwakeGuard.acquire(.system, reason: "Indexing")
        let show = try KeepAwakeGuard.display("Slide show")
        system.waitUntilIdle()
        display.waitUntilIdle()
        #expect(system.count == 2 && display.count == 1)
        #expect(build.isActive && show.isActive && index.isActive)
        show.release()
        display.waitUntilIdle()
        #expect(system.count == 2 && display.count == 0)
        build.release()
        build.release()
        #expect(system.count == 1)
        index.release()
        system.waitUntilIdle()
        #expect(system.count == 0)
    }
    #endif
    #endif
}
