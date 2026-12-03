import Foundation
import Testing
@testable import Rune

/// `tooling/perf_warn/launch.rs::process_age` (`edb36c63f` web page age, `d47072718` Linux to a
/// fraction of a millisecond instead of a 10 ms tick).
@Suite("Sync3355RuntimeToolingProcessAgeTests")
struct Sync3355RuntimeToolingProcessAgeTests {
    // `pid (comm with ) paren) S ppid ...`: field 22 (`starttime`) is the 20th after the `)`.
    private func stat(start: Int) -> String {
        let after = (3...21).map { "\($0)" } + ["\(start)", "23", "24"]
        return "4242 (rune app) x) " + after.joined(separator: " ") + "\n"
    }

    @Test("the start tick is read after the command's last closing parenthesis")
    func parsesStartAfterLastParen() {
        // now 10.0 s, start tick 900 @ 100 Hz = 9.00 s: the age lies in (0.99, 1.00].
        let age = PerfLaunch.linuxProcessAge(stat: stat(start: 900), schedstat: nil, status: nil,
                                             ticksPerSecond: 100, bootNow: 10.0)
        #expect(age != nil)
        #expect(abs((age ?? 0) - 0.995) < 1e-9, "no schedstat: the middle of the tick")
    }

    @Test("a never-blocked thread's run time is the age, clamped to the tick")
    func neverBlockedUsesRunTime() {
        let status = "Name:\trune\nvoluntary_ctxt_switches:\t0\nnonvoluntary_ctxt_switches:\t3\n"
        // ran 0.9925 s (on CPU 0.99 s + waiting 0.0025 s), inside [0.99, 1.00].
        let age = PerfLaunch.linuxProcessAge(stat: stat(start: 900), schedstat: "990000000 2500000 7\n",
                                             status: status, ticksPerSecond: 100, bootNow: 10.0)
        #expect(abs((age ?? 0) - 0.9925) < 1e-9)
        // Below the tick: clamped up to the earliest.
        let low = PerfLaunch.linuxProcessAge(stat: stat(start: 900), schedstat: "100000000 0 1\n",
                                             status: status, ticksPerSecond: 100, bootNow: 10.0)
        #expect(abs((low ?? 0) - 0.99) < 1e-9)
    }

    @Test("a thread that blocked takes the middle of what is left of the tick")
    func blockedTakesMiddleOfRemainingTick() {
        let status = "voluntary_ctxt_switches:\t12\n"
        let age = PerfLaunch.linuxProcessAge(stat: stat(start: 900), schedstat: "992000000 0 1\n",
                                             status: status, ticksPerSecond: 100, bootNow: 10.0)
        #expect(abs((age ?? 0) - (0.992 + 1.0) / 2) < 1e-9)
    }

    @Test("zero schedstat counts as no stats; bad input reports nothing")
    func zeroStatsAndBadInput() {
        let age = PerfLaunch.linuxProcessAge(stat: stat(start: 900), schedstat: "0 0 0\n",
                                             status: "voluntary_ctxt_switches:\t0\n",
                                             ticksPerSecond: 100, bootNow: 10.0)
        #expect(abs((age ?? 0) - 0.995) < 1e-9)
        #expect(PerfLaunch.linuxProcessAge(stat: "no paren here", schedstat: nil, status: nil,
                                           ticksPerSecond: 100, bootNow: 10) == nil)
        #expect(PerfLaunch.linuxProcessAge(stat: stat(start: 900), schedstat: nil, status: nil,
                                           ticksPerSecond: 0, bootNow: 10) == nil)
        // A start after now clamps the age at zero.
        #expect(PerfLaunch.linuxProcessAge(stat: stat(start: 5000), schedstat: nil, status: nil,
                                           ticksPerSecond: 100, bootNow: 10) == 0)
    }

    @Test("a page's age is performance.now read raw; non-finite or negative readings are nil")
    func pageAge() {
        #expect(PerfLaunch.pageAge(performanceNowMs: 1500) == 1.5)
        #expect(PerfLaunch.pageAge(performanceNowMs: 0) == 0)
        #expect(PerfLaunch.pageAge(performanceNowMs: -1) == nil)
        #expect(PerfLaunch.pageAge(performanceNowMs: .nan) == nil)
        #expect(PerfLaunch.pageAge(performanceNowMs: .infinity) == nil)
        #expect(PerfLaunch.pageAge(performanceNowMs: nil) == nil)
    }

    @Test("the running process has an age on desktop hosts")
    func runningProcessHasAge() {
        #if os(macOS) || os(Linux) || os(Windows)
        let age = PerfLaunch.processAge()
        #expect(age != nil)
        #expect((age ?? -1) >= 0)
        #endif
    }
}
