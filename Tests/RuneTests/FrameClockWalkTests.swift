import Testing
import RuneMotion
@testable import Rune

@Suite("Frame target, hold and presentation sequences")
struct FrameClockWalkTests {
    @Test func allFiveEventSequencesMatchTheIndependentClock() {
        let a = TrackId(index: 1, generation: 1)
        let b = TrackId(index: 2, generation: 1)
        enum Input {
            case hold(Double), draw(Double, Bool, [TrackId]), present(Double)
        }
        let actions: [Input] = [
            .hold(0.001), .hold(0.012),
            .draw(0.004, false, [b]), .draw(0.004, true, [a]),
            .draw(0.035, false, [b, a]), .draw(0.3, true, []),
            .present(0.004), .present(0.06), .present(0.6)
        ]
        let length = 5
        let sequenceCount = (0..<length).reduce(1) { count, _ in count * actions.count }
        for sequence in 0..<sequenceCount {
            let clock = FrameClock()
            var previous: Double = 0
            var pending: [TrackId] = []
            var cursor = sequence
            for index in 0..<length {
                let input = actions[cursor % actions.count]
                cursor /= actions.count
                switch input {
                case .hold(let time):
                    previous = max(previous, time)
                    pending = []
                    clock.hold(at: time)
                case .draw(let time, let running, let started):
                    let elapsed = min(0.25, max(0, time - previous))
                    // A rest frame cannot advance beyond its wall time,
                    // including repeated targets and refresh above 120 Hz.
                    let dt = min(1 / 120.0, elapsed)
                    let catchUp = running ? elapsed - dt : 0
                    let got = clock.frameStep(at: time, running: running)
                    guard got == FrameClockStep(catchUp: catchUp, dt: dt) else {
                        Issue.record("step \(index) of sequence \(sequence) split to \(got), expected catchUp \(catchUp), dt \(dt)")
                        return
                    }
                    clock.recordStepStarts(started)
                    previous = max(previous, time)
                    pending = started
                case .present(let time):
                    let lag = min(0.25, max(0, time - previous))
                    let actual = clock.takePresentedDelay(done: time)
                    // A caller delays only a nonempty set of late tracks.
                    guard (actual.late > 0 ? actual.starts : []) == (lag > 0 ? pending : []),
                          actual.starts.isEmpty || actual.late == lag else {
                        Issue.record("receipt \(index) of sequence \(sequence) returned \(actual)")
                        return
                    }
                    pending = []
                }
                guard clock.lastTarget == previous else {
                    Issue.record("time moved backwards at \(index) of sequence \(sequence)")
                    return
                }
            }
        }
    }

    @Test func holdEvenBeforeTheLastTargetClearsThatPresentation() {
        let clock = FrameClock(start: 12)
        _ = clock.frameStep(at: 12.1, running: true)
        clock.recordStepStarts([TrackId(index: 1, generation: 0)])
        clock.hold(at: 12.05)
        let receipt = clock.takePresentedDelay(done: 12.3)
        #expect(receipt.starts.isEmpty)
        #expect(receipt.late == 0)
        #expect(clock.lastTarget == 12.1)
    }
}
