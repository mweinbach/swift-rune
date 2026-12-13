import Foundation
import Testing
@testable import Rune

@Suite("Desktop memory pressure")
struct MemoryPressureTests {
    private final class Wakes: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    @Test func coalescedDispatchEventsUseHighestSeverity() {
        #expect(MemoryPressure.macOS(flags: 0) == nil)
        #expect(MemoryPressure.macOS(flags: 8) == nil)
        #expect(MemoryPressure.macOS(flags: 1) == .normal)
        #expect(MemoryPressure.macOS(flags: 2) == .warning)
        #expect(MemoryPressure.macOS(flags: 3) == .warning)
        #expect(MemoryPressure.macOS(flags: 4) == .critical)
        #expect(MemoryPressure.macOS(flags: 7) == .critical)
    }

    @Test func availablePagesUseStrictThresholdsWithoutOverflow() {
        func info(_ available: UInt64, total: UInt64 = 1000) -> MemoryPressure? {
            MemoryPressure.meminfo("MemAvailable:  \(available) kB\nCached: 42 kB\nMemTotal: \(total) kB\n")
        }
        #expect(info(49) == .critical)
        #expect(info(50) == .warning)
        #expect(info(99) == .warning)
        #expect(info(100) == .normal)
        #expect(info(.max) == .normal)
        #expect(info(.max / 16, total: .max) == .warning)
        #expect(info(0, total: 0) == nil)
        #expect(MemoryPressure.meminfo("MemTotal: 1000 kB\nMemFree: 30 kB\n") == nil)
        #expect(MemoryPressure.meminfo("MemAvailable: -1 kB\nMemTotal: 2 kB\n") == nil)
    }

    @Test func pressureStallAveragesUseOnlyTheTenSecondWindow() {
        func pressure(_ some: String, _ full: String) -> MemoryPressure? {
            MemoryPressure.psi("some avg60=70 avg10=\(some) total=6\nfull avg10=\(full) avg300=35\n")
        }
        #expect(pressure("9.99", "1.99") == .normal)
        #expect(pressure("10.00", "0.0") == .warning)
        #expect(pressure("0.00", "2") == .warning)
        #expect(pressure("40.00", "0") == .critical)
        #expect(pressure("0.00", "10.0") == .critical)
        #expect(pressure("NaN", "-1") == nil)
        #expect(MemoryPressure.psi("full avg10=2.5") == .warning)
        #expect(MemoryPressure.psi("unknown avg10=90\nsome avg60=42\n") == nil)
    }

    @Test func onlyUnifiedCgroupPathsAndFiniteLimitsApply() {
        #expect(MemoryPressure.cgroupPath("1:memory:/legacy\n0::/user.slice/run\n") == "/user.slice/run")
        #expect(MemoryPressure.cgroupPath("0::/\n") == "/")
        for path in ["0::", "1:memory:/legacy", "0::relative", "0::/a/../b"] {
            #expect(MemoryPressure.cgroupPath(path) == nil)
        }
        #expect(MemoryPressure.cgroup(current: "100", limit: "max\n") == nil)
        #expect(MemoryPressure.cgroup(current: "100", limit: "0") == nil)
        #expect(MemoryPressure.cgroup(current: "900\n", limit: "1000\n") == .normal)
        #expect(MemoryPressure.cgroup(current: "950", limit: "1000") == .warning)
        #expect(MemoryPressure.cgroup(current: "1200", limit: "1000") == .critical)
    }

    @Test func eventGateFiresOnEntryAndEscalationOncePerPeak() {
        var gate = MemoryPressureGate(recoveryHold: 0)
        func observe(_ level: MemoryPressure, at t: Double) -> Bool { gate.observe(level, at: t) }
        #expect(!observe(.normal, at: 0))
        #expect(observe(.warning, at: 1))
        #expect(!observe(.warning, at: 2))
        #expect(observe(.critical, at: 3))
        #expect(!observe(.warning, at: 4))
        #expect(!observe(.critical, at: 18))
        #expect(!observe(.normal, at: 19))
        #expect(!gate.lowMemory)
        #expect(observe(.warning, at: 20))
        #expect(!observe(.normal, at: 21))
        #expect(!observe(.warning, at: 22))
        #expect(gate.lowMemory)
        #expect(observe(.critical, at: 23))
    }

    @Test func pollingAbsorbsShortDipsUntilRecoveryIsSustained() {
        var gate = MemoryPressureGate()
        func observe(_ level: MemoryPressure, at t: Double) -> Bool { gate.observe(level, at: t) }
        #expect(observe(.warning, at: 0))
        #expect(!observe(.normal, at: 2))
        #expect(!observe(.warning, at: 4))
        #expect(!observe(.normal, at: 6))
        #expect(!observe(.normal, at: 10))
        #expect(gate.lowMemory)
        #expect(!observe(.normal, at: 11))
        #expect(!gate.lowMemory)
        #expect(observe(.warning, at: 12))
    }

    @Test func twoWindowsShareSamplingAndAnUnconsumedWarningCoalesces() {
        var samples: [MemoryPressure] = [.warning, .critical, .critical, .warning]
        let watch = MemoryPressureWatch(interval: 2) { samples.removeFirst() }
        let a = Wakes(), b = Wakes()
        do {
            let first = MemoryPressureWatch.Subscription(watch: watch, waker: Waker { a.increment() })
            let second = MemoryPressureWatch.Subscription(watch: watch, waker: Waker { b.increment() })
            #expect(first.takeWarning(at: 0))
            #expect(!first.takeWarning(at: 1))
            #expect(first.takeWarning(at: 2))
            #expect(b.value == 1)
            #expect(second.takeWarning(at: 2))
            #expect(!second.takeWarning(at: 3))
            #expect(!first.takeWarning(at: 4))
            #expect(a.value == 0)
            #expect(samples.count == 1)
        }
        #expect(!watch.lowMemory)
        let next = MemoryPressureWatch.Subscription(watch: watch, waker: Waker())
        #expect(next.takeWarning(at: 4))
        #expect(samples.isEmpty)
    }

    @Test func restPrecedesWarningAndOnlyVisibleStaleWindowsWake() {
        struct Model {
            var log: [String] = []
            var dirty = false
        }
        let app = App(title: "Pressure", size: Vec2(120, 80), state: Model()) { _, _ in el() }
            .onRest { state, _ in state.log.append("rest"); return false }
            .onMemoryWarning { state, _ in state.log.append("warning"); return state.dirty }
        let rt = app.headlessRuntime()
        let wakes = Wakes()
        rt.waker.setCallback { wakes.increment() }
        let clean = rt.memoryWarning(all: false, launcher: false, at: 0.1)
        #expect(clean.ranHook)
        #expect(clean.effect == .giveBackUnused)
        #expect(rt.state.log == ["rest", "warning"])
        #expect(wakes.value == 0)
        rt.update(at: 0.2) { state, _ in state.dirty = true }
        let before = wakes.value
        _ = rt.memoryWarning(all: false, launcher: false, at: 0.3)
        #expect(wakes.value == before + 1)
        let hidden = rt.memoryWarning(all: true, launcher: false, at: 0.4)
        #expect(rt.state.log == ["rest", "warning", "rest", "warning", "rest", "warning"])
        #expect(hidden.effect == .giveBackAll)
        #expect(wakes.value == before + 1)
    }

    @Test func hiddenDesktopPressureKeepsOnlyLauncherImages() {
        let rt = Runtime(state: 0, viewport: Vec2(120, 80)) { _, _ in
            el().size(40, 40).pixels(Pixels.fromRGBA(width: 1, height: 1, rgba: [51, 0, 255, 255]))
        }
        _ = rt.frame(at: 0)
        #expect(rt.imagePacker.pageCount > 0)
        _ = rt.memoryWarning(all: false, launcher: false, at: 0.1)
        #expect(rt.imagePacker.pageCount > 0)
        _ = rt.memoryWarning(all: true, launcher: true, at: 0.2)
        #expect(rt.imagePacker.pageCount > 0)
        _ = rt.memoryWarning(all: true, launcher: false, at: 0.3)
        #expect(rt.imagePacker.pageCount == 0)
        _ = rt.frame(at: 0.4)
        #expect(rt.imagePacker.pageCount > 0)
    }

    @Test func mobileHostReleasesBeforeHooksEvenWithoutADraw() {
        var calls: [String] = []
        let rt = Runtime(state: 0, viewport: Vec2(120, 80)) { _, _ in el() }
        rt.onRest = { _, _ in calls.append("rest"); return false }
        rt.setLiveVisible(false, at: 0)
        rt.trimEmbeddedMemory(all: true, at: 0.1) { calls.append("give back") }
        #expect(calls == ["give back", "rest"])
        let stale = rt.trimEmbeddedMemory(all: true, at: 0.2, warning: { state, _ in
            state += 1
            calls.append("warning")
            return true
        }) { calls.append("give back") }
        #expect(stale)
        #expect(rt.state == 1)
        #expect(calls == ["give back", "rest", "give back", "rest", "warning"])
    }

    @Test func secondaryWindowOverridesCallbacksAndDeliversHiddenEffects() throws {
        let app = App(title: "Secondary", size: Vec2(120, 80), state: 0) { _, _ in el() }
            .onMemoryWarning { state, _ in state = -1; return true }
        let spec = AppWindowSpec(app: app).onMemoryWarning { state, tx in
            state += 1
            tx.requestPoll()
            return false
        }
        let entry = TypedHostedWindowEntry(spec: spec, handle: WindowHandle(title: "Secondary"), secondary: true)
        let rt = try #require(entry.createRuntime(pixelScale: 1, systemDark: false,
            reducedMotion: false, waker: Waker()) as? Runtime<Int>)
        let delivery = rt.memoryWarning(all: true, launcher: true, at: 12)
        #expect(rt.state == 1)
        var effects: [String] = []
        let ended = delivery.flush(shell: { effects.append("shell") }, publish: { effects.append("publish") },
                                   ended: { false }, frameRequested: { true }, schedule: { effects.append("timer") })
        #expect(!ended)
        #expect(effects == ["shell", "publish", "timer"])
        #expect(rt.nextWakeDeadline == 12)
    }

    #if os(Linux) && canImport(CRuneDesktopServices)
    @Test func linuxHostCombinesSystemAndLocalPressure() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("pressure"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func put(_ file: String, _ text: String) throws {
            try text.write(to: dir.appendingPathComponent(file), atomically: false, encoding: .utf8)
        }
        func sample() -> MemoryPressure { .linux(proc: dir.path, cgroup: dir.path) }
        #expect(sample() == .normal)
        try put("meminfo", "MemTotal: 1000 kB\nMemAvailable: 70 kB\n")
        #expect(sample() == .warning)
        try put("memory.current", "996\n")
        try put("memory.max", "1000\n")
        #expect(sample() == .critical)
        try put("memory.max", "max\n")
        #expect(sample() == .warning)
        try put("pressure/memory", "some avg10=50\n")
        #expect(sample() == .critical)
        try put("pressure/memory", "invalid\n")
        try put("memory.pressure", "full avg10=15\n")
        #expect(sample() == .critical)
    }
    #endif
}
