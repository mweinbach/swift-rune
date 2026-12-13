import Foundation
#if os(macOS)
import Dispatch
#elseif os(Windows)
import CRuneWin32
#endif

#if os(Linux) && canImport(CRuneDesktopServices)
extension MemoryPressure {
    private static let cgroupDirectory: String? = {
        let path = LinuxSystemFiles.read("/proc/self/cgroup").flatMap(cgroupPath)
        if let path { return "/sys/fs/cgroup" + path }
        return nil
    }()

    static func linux() -> Self { linux(proc: "/proc", cgroup: cgroupDirectory) }

    static func linux(proc: String, cgroup dir: String?) -> Self {
        let read = LinuxSystemFiles.read
        var level = max(read(proc + "/pressure/memory").flatMap(psi) ?? .normal,
                        read(proc + "/meminfo").flatMap(meminfo) ?? .normal)
        if let dir {
            level = max(level, read(dir + "/memory.pressure").flatMap(psi) ?? .normal)
            if let current = read(dir + "/memory.current"), let limit = read(dir + "/memory.max") {
                level = max(level, cgroup(current: current, limit: limit) ?? .normal)
            }
        }
        return level
    }
}
#endif

/// A single pressure gate serves all live desktop windows. Linux and Windows
/// sample on existing event-loop turns, so an idle host needs no new timer.
/// A macOS dispatch source wakes the windows when pressure changes.
final class MemoryPressureWatch: @unchecked Sendable {
    #if os(Linux) && canImport(CRuneDesktopServices)
    static let shared = MemoryPressureWatch(interval: 2, probe: MemoryPressure.linux)
    #elseif os(Windows)
    static let shared = MemoryPressureWatch(interval: 1) { rune_win_low_memory() != 0 ? .warning : .normal }
    #else
    static let shared = MemoryPressureWatch()
    #endif

    private struct Window {
        let waker: Waker
        var pending = false
    }

    final class Subscription {
        private let watch: MemoryPressureWatch

        init(watch: MemoryPressureWatch = .shared, waker: Waker) {
            self.watch = watch
            watch.attach(ObjectIdentifier(self), waker: waker)
        }

        func takeWarning(at now: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
            watch.poll(ObjectIdentifier(self), at: now)
        }

        deinit { watch.detach(ObjectIdentifier(self)) }
    }

    private let lock = NSLock()
    private let interval: Double
    private let probe: (() -> MemoryPressure)?
    private var windows: [ObjectIdentifier: Window] = [:]
    private var gate: MemoryPressureGate
    private var lastProbe: Double?
    #if os(macOS)
    private var source: (any DispatchSourceMemoryPressure)?
    private var generation: UInt64 = 0
    #endif

    init(interval: Double = 0, probe: (() -> MemoryPressure)? = nil) {
        self.interval = interval
        self.probe = probe
        gate = MemoryPressureGate(recoveryHold: probe == nil ? 0 : 5)
    }

    var lowMemory: Bool { lock.withLock { gate.lowMemory } }
    var currentLevel: MemoryPressure { lock.withLock { gate.level } }

    private func attach(_ id: ObjectIdentifier, waker: Waker) {
        lock.withLock {
            windows[id] = Window(waker: waker)
            #if os(macOS)
            guard source == nil, probe == nil else { return }
            generation &+= 1
            let current = generation
            let pressure = DispatchSource.makeMemoryPressureSource(
                eventMask: [.normal, .warning, .critical], queue: .main)
            pressure.setEventHandler { [weak self] in
                self?.receive(generation: current)
            }
            source = pressure
            pressure.resume()
            #endif
        }
    }

    private func detach(_ id: ObjectIdentifier) {
        let removed = lock.withLock {
            let removed = windows.removeValue(forKey: id)
            if windows.isEmpty {
                lastProbe = nil
                gate = MemoryPressureGate(recoveryHold: probe == nil ? 0 : 5)
                #if os(macOS)
                source?.cancel()
                source = nil
                #endif
            }
            return removed
        }
        withExtendedLifetime(removed) {}
    }

    /// Mark all windows before waking any of them. A waker can re-enter a
    /// host or release the last reference to a subscription.
    private func record(_ level: MemoryPressure, at now: Double, polling: ObjectIdentifier?) -> [Waker] {
        guard gate.observe(level, at: now) else { return [] }
        var wakes: [Waker] = []
        for id in windows.keys where windows[id]?.pending == false {
            windows[id]?.pending = true
            if id != polling, let wake = windows[id]?.waker { wakes.append(wake) }
        }
        return wakes
    }

    #if os(macOS)
    private func receive(generation current: UInt64) {
        let wakes = lock.withLock { () -> [Waker] in
            guard let source, generation == current,
                  let level = MemoryPressure.macOS(flags: source.data.rawValue) else { return [] }
            return record(level, at: ProcessInfo.processInfo.systemUptime, polling: nil)
        }
        for wake in wakes { wake.wake() }
    }
    #endif

    private func poll(_ id: ObjectIdentifier, at now: Double) -> Bool {
        var wakes: [Waker] = []
        let pending = lock.withLock {
            if let probe, lastProbe.map({ now - $0 >= interval }) ?? true {
                lastProbe = now
                wakes = record(probe(), at: now, polling: id)
            }
            guard windows[id]?.pending == true else { return false }
            windows[id]?.pending = false
            return true
        }
        for wake in wakes { wake.wake() }
        return pending
    }
}
