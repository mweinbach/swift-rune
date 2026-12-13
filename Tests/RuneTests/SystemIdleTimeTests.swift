import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch)
import Dispatch
#endif

// crates/rune/src/power/tests.rs (#6241)
@Suite struct SystemIdleTimeTests {
    @Test func windowsCounterWrapsAtThirtyTwoBits() {
        #expect(SystemIdleTime.windows(now: 2_500, lastInput: 1_000) == .milliseconds(1_500))
        #expect(SystemIdleTime.windows(now: 42, lastInput: 42) == .zero)
        #expect(SystemIdleTime.windows(now: 0, lastInput: 0) == .zero)
        #expect(SystemIdleTime.windows(now: 10, lastInput: .max) == .milliseconds(11))
        #expect(SystemIdleTime.windows(now: 0, lastInput: .max) == .milliseconds(1))
        #expect(SystemIdleTime.windows(now: 500, lastInput: .max - 999) == .milliseconds(1_500))
        #expect(SystemIdleTime.windows(now: .max, lastInput: 0) == .milliseconds(UInt32.max))
    }

    @Test func coreGraphicsRejectsNonFiniteNegativeOrOutOfRangeIntervals() {
        for value in [Double.nan, .infinity, -.infinity, -1, -0.0001, .greatestFiniteMagnitude, Double(UInt64.max)] {
            #expect(SystemIdleTime.mac(seconds: value) == nil)
        }
        #expect(SystemIdleTime.mac(seconds: 0) == .zero)
        #expect(SystemIdleTime.mac(seconds: -0.0) == .zero)
        #expect(SystemIdleTime.mac(seconds: 42.5) == .milliseconds(42_500))
        #expect(SystemIdleTime.mac(seconds: 0.25) == .milliseconds(250))
        #expect(SystemIdleTime.mac(seconds: 0.9999999997) == .seconds(1))
        #expect(SystemIdleTime.mac(seconds: 1.000000001) == .nanoseconds(1_000_000_001))
    }

    @Test func publicIdleTimeIsOptionalAndNonnegative() {
        let reading: Duration? = systemIdleTime()
        #if os(macOS) || os(Windows) || os(Linux)
        if let reading { #expect(reading >= .zero) }
        #else
        #expect(reading == nil)
        #endif
    }

    #if canImport(Dispatch) && !os(WASI)
    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Duration = .zero
        private var calls = 0
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        var count: Int { lock.withLock { calls } }
        var now: Duration {
            get { lock.withLock { current } }
            set { lock.withLock { current = newValue } }
        }
        func read() -> Duration? {
            let index = lock.withLock { calls += 1; return calls }
            entered.signal()
            guard release.wait(timeout: .now() + 10) == .success else { return nil }
            return index == 1 ? .seconds(30) : index == 2 ? nil : .seconds(1)
        }
    }

    private func waitFor(_ check: () -> Bool) -> Bool {
        let limit = ContinuousClock.now + .seconds(3)
        while !check() {
            if ContinuousClock.now >= limit { return false }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return true
    }

    @Test func stalledProbesNeverBlockOrDuplicateAndRecoverAfterBackoff() throws {
        let probe = Probe()
        let cache = AsyncIdleCache(now: { probe.now }, probe: probe.read)
        let started = ContinuousClock.now
        #expect(cache.query() == nil)
        #expect(ContinuousClock.now - started < .milliseconds(500))
        try #require(probe.entered.wait(timeout: .now() + 3) == .success)
        let stalled = ContinuousClock.now
        probe.now = .seconds(15)
        for _ in 0..<64 { #expect(cache.query() == nil) }
        #expect(ContinuousClock.now - stalled < .milliseconds(500))
        #expect(probe.count == 1)
        probe.release.signal()
        try #require(waitFor { cache.query() == .seconds(30) })
        probe.now = .seconds(14)
        #expect(cache.query() == .seconds(30))
        probe.now = .milliseconds(15_249)
        #expect(cache.query() == .milliseconds(30_249))
        #expect(probe.count == 1)

        probe.now = .milliseconds(15_250)
        #expect(cache.query() == .milliseconds(30_250))
        try #require(probe.entered.wait(timeout: .now() + 3) == .success)
        probe.now = .seconds(30)
        for _ in 0..<64 { #expect(cache.query() == .seconds(45)) }
        #expect(probe.count == 2)
        probe.release.signal()
        try #require(waitFor { cache.query() == nil })
        probe.now = .milliseconds(34_999)
        #expect(cache.query() == nil)
        #expect(probe.count == 2)
        probe.now = .seconds(35)
        #expect(cache.query() == nil)
        try #require(probe.entered.wait(timeout: .now() + 3) == .success)
        probe.release.signal()
        try #require(waitFor { cache.query() == .seconds(1) })
        #expect(probe.count == 3)
    }

    #if os(Linux)
    /// Run in a private session bus with Tests/Support/LinuxPower/idle.py.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_SYSTEM_IDLE"] != nil))
    func observesPrivateIdleBus() throws {
        let mode = ProcessInfo.processInfo.environment["RUNE_TEST_SYSTEM_IDLE"]
        let started = ContinuousClock.now
        #expect(systemIdleTime() == nil)
        #expect(ContinuousClock.now - started < .milliseconds(500))
        let values: [Duration]
        switch mode {
        case "preference": values = [.milliseconds(1_250), .seconds(15), .seconds(45), .seconds(90)]
        case "malformed": values = [.seconds(UInt32.max)]
        case "maximum": values = [.milliseconds(UInt64.max)]
        case "timeout": values = [.seconds(50)]
        default: Issue.record("Unknown idle test fixture"); return
        }
        for expected in values {
            try #require(waitFor {
                guard let sample = systemIdleTime() else { return false }
                return sample >= expected && sample < expected + .milliseconds(100)
            })
        }
    }
    #endif
    #endif
}
