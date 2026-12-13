#if os(Linux) && canImport(Glibc) && canImport(Dispatch)
import CRuneLinux
import Dispatch
import Foundation
import Glibc

/// Rest requests across windows share one worker and a cooldown measured
/// from completion. A separate one-shot returns memory after shader builds.
final class WindowHeapTrim: @unchecked Sendable {
    static let shared = WindowHeapTrim()
    private let condition = NSCondition()
    private var state = HeapTrimState.idle(lastDone: nil)
    private var startup = PostCompileTrim.pending
    private var completedTrims: UInt64 = 0
    private var lastElapsed: Double = 0

    private let probeLock = NSLock()
    private var result = WindowHeapProbe.Cache.unknown

    var trimCalls: UInt64 { condition.withLock { completedTrims } }
    var lastDuration: Double { condition.withLock { lastElapsed } }

    func usesGlibcAllocator() -> Bool {
        probeLock.withLock {
            result.resolve {
                let mask = rune_linux_heap_counter_mask()
                guard mask != 0 else { return nil }
                var pointer: UnsafeMutableRawPointer?
                return WindowHeapProbe.probe(mask: mask, sample: {
                    let usage = rune_linux_heap_sample()
                    return WindowHeapSample(arena: usage.arena, mapped: usage.mapped)
                }, allocate: { size in
                    pointer = rune_linux_heap_allocate(UInt64(size))
                    return pointer != nil
                }, release: {
                    rune_linux_heap_release(pointer)
                    pointer = nil
                }, retry: { attempt, noisy in
                    if noisy && attempt >= 4 { _ = usleep(1000) }
                    else { _ = sched_yield() }
                })
            }
        }
    }

    private func shouldRun(forceCHeap: Bool) -> Bool {
        HeapTrimSettings.isTrimEnabled() &&
            (forceCHeap || HeapTrimSettings.isTrimCHeapEnabled || usesGlibcAllocator())
    }

    func postCompile() {
        guard HeapTrimSettings.isTrimEnabled(),
              condition.withLock({ startup.start() }) else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            if shouldRun(forceCHeap: false) { _ = rune_linux_heap_trim() }
            condition.withLock {
                startup.finish(completed: true)
                condition.broadcast()
            }
        }
    }

    func schedule(forceCHeap: Bool = false) {
        guard HeapTrimSettings.isTrimEnabled() else { return }
        let due = condition.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            return !stepHeapTrim(state: &state, event: .rested(now: now)).isEmpty
        }
        guard due else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            // Keep the allocator probe and noisy retries off the event thread.
            let allowed = shouldRun(forceCHeap: forceCHeap)
            let started = ProcessInfo.processInfo.systemUptime
            let called = allowed && rune_linux_heap_trim() != 0
            let finished = ProcessInfo.processInfo.systemUptime
            condition.withLock {
                if called {
                    completedTrims &+= 1
                    lastElapsed = max(0, finished - started)
                    _ = stepHeapTrim(state: &state, event: .finished(now: finished))
                } else {
                    // No trim completed, so an inconclusive probe remains retryable.
                    state = .idle(lastDone: nil)
                }
                condition.broadcast()
            }
        }
    }

    func waitIdle() {
        condition.lock()
        defer { condition.unlock() }
        while state == .running || startup == .running { condition.wait() }
    }
}
#endif
