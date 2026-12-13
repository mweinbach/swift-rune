import Testing
@testable import Rune

@Suite("GPU pacing waiter lifecycle")
struct GpuPaceThreadTests {
    @Test func spawnTimeoutReplacementAndCloseReturnTheirOldOwners() {
        var state = GpuPaceThreadState<Int>.stopped
        #expect(state.waiter == nil)
        #expect(!state.isRunning { _ in true })
        #expect(state.step(.idleTimeout) == nil)
        #expect(state.step(.close) == nil)
        #expect(state == .stopped)
        #expect(state.step(.spawned(1)) == nil)
        #expect(state == .running(1))
        #expect(state.isRunning { $0 == 1 })
        #expect(!state.isRunning { $0 == 2 })
        #expect(state.step(.idleTimeout) == 1)
        #expect(state == .stopped)
        #expect(state.step(.spawned(2)) == nil)
        #expect(state.step(.close) == 2)
        #expect(state == .stopped)
        #expect(state.step(.spawned(3)) == nil)
        #expect(state.step(.spawned(4)) == 3)
        #expect(state.waiter == 4)
    }

    @Test func staleTimeoutCannotShutDownANewerWaiter() {
        var state = GpuPaceThreadState<Int>.stopped
        #expect(state.step(.spawned(10)) == nil)
        #expect(state.step(.idleTimeout) == 10)
        #expect(state.step(.spawned(11)) == nil)
        if state.isRunning(where: { $0 == 10 }) { state.step(.idleTimeout) }
        #expect(state == .running(11))
    }
}
