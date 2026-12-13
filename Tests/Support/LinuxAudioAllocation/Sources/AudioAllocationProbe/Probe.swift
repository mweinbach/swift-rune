import CAllocationCounter
import Rune
#if os(Linux)
import Glibc
#endif

// Mirrors rune-media/tests/audio_alloc.rs in its own process. Swift Testing
// and XCTest allocate to emit test events, which would skew worker counts.
@main
struct AudioAllocationProbe {
    static func main() throws {
        #if os(Linux)
        guard rune_probe_allocation_counter_available() != 0 else {
            print("Skipped audio allocation checks on non-glibc Linux")
            return
        }

        // Confirm that allocations originating inside the Swift runtime count.
        rune_probe_count_allocations()
        let calibration = [Int16](repeating: 500, count: 960)
        let check = rune_probe_stop_counting()
        precondition(check.caller > 0, "The allocation counter did not observe Swift array storage")

        let output = try AudioOutput.openSilent(
            .new(format: .i16, sampleRate: 48_000, channels: 2).bufferDuration(.milliseconds(500))
        )
        let bytes = [UInt8](repeating: 0, count: 480 * 4)
        func pushAndObserve() throws {
            precondition(output.hasCapacity(480))
            let frames = try output.pushI16(calibration).get()
            let accepted = try output.pushBytes(bytes).get()
            precondition(frames == 480 && accepted == bytes.count)
            _ = output.freeFrames
            _ = output.freeBytes
            _ = output.position
            _ = output.heardFrames
            _ = output.heardDuration
            _ = output.isPlaying
            output.setVolume(0.75)
            output.setMuted(false)
            precondition(output.takeEvents().isEmpty)
            output.flush()
        }

        try pushAndObserve()
        rune_probe_count_allocations()
        for _ in 0..<20 { try pushAndObserve() }
        let paused = rune_probe_stop_counting()
        precondition(paused.caller == 0, "Paused audio calls allocated \(paused.caller) times")

        for _ in 0..<20 { _ = try output.pushI16(calibration).get() }
        output.play()
        var spins = 0
        while output.heardFrames < 960 {
            precondition(spins < 400, "Silent audio output did not begin playing")
            usleep(5_000)
            spins += 1
        }
        let target = output.heardFrames + 5_760
        spins = 0
        rune_probe_count_allocations()
        while output.heardFrames < target {
            precondition(spins < 400, "Silent audio output stalled")
            if output.hasCapacity(480) { _ = try output.pushI16(calibration).get() }
            _ = output.position
            usleep(5_000)
            spins += 1
        }
        let playing = rune_probe_stop_counting()
        precondition(playing.process == 0, "Audio playback allocated \(playing.process) times")
        print("Audio push, queries, flush and playback ran without steady-state heap allocation")
        #else
        print("Skipped the Linux audio allocation probe")
        #endif
    }
}
