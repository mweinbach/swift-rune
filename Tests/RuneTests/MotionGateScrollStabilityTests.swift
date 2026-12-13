// crates/rune/tests/motion_gate_ci.rs and motion_gate/check_tests.rs
import Testing
@testable import Rune

@Suite("Motion gate during pinned scroll and fold transitions")
struct MotionGateScrollStabilityTests {
    private typealias Flags = MotionGateSnapFlags

    private func scroll(_ count: Int, _ values: (Int) -> (Float, Float)) -> MotionGateRecording {
        let recording = MotionGateRecording(size: (400, 600), hz: 120)
        recording.frames = count
        recording.scrollTracks = (0..<count).map {
            let (offset, maxY) = values($0)
            return [.init(path: "vp", offsetY: offset, maxY: maxY, pinned: true)]
        }
        return recording
    }

    private func contains(_ recording: MotionGateRecording, _ kind: String) -> Bool {
        motionGateCheck(recording).contains { $0.kind == kind }
    }

    @Test func opposingMotionAndRapidReversalFailButDelayedReversalPasses() {
        let opposite = scroll(40) { k in
            let delta = Float(min(4, max(0, k - 9)))
            return (500 - 3 * delta, 500 + 5 * delta)
        }
        #expect(contains(opposite, "scroll-fight"))
        let flip = scroll(40) { k in
            let offset = 500 + Float(max(0, 6 - abs(k - 15)))
            return (offset, offset)
        }
        #expect(contains(flip, "scroll-fight"))
        let delayed = scroll(140) { k in
            let rise = Float(min(25, max(0, k - 9))) * 10
            let fall = Float(min(5, max(0, k - 114))) * 5
            let offset = 500 + rise - fall
            return (offset, offset)
        }
        #expect(!contains(delayed, "scroll-fight"))
    }

    private func makeSnap(y: Float, height: Float, flags: UInt8 = 0, stuck: Float = 0) -> MotionGateSnap {
        let rect: [Float] = [0, y, 400, height]
        return MotionGateSnap(rect: rect, vis: rect, op: 1, scale: 1, flags: flags | Flags.ink, stuck: stuck)
    }

    private func pinned(_ ys: [Float], input: Int? = nil) -> MotionGateRecording {
        let recording = scroll(ys.count) { k in
            let position = 500 - Float(k * 4)
            return (position, position)
        }
        recording.start = 1
        let viewport = MotionGateTrack(path: "vp")
        let row = MotionGateTrack(path: "vp/row", parent: 0)
        for (k, y) in ys.enumerated() {
            viewport.frames.append((k, makeSnap(y: 0, height: 600)))
            row.frames.append((k, makeSnap(y: y, height: 32, flags: k >= 5 ? Flags.scrolling : 0)))
        }
        recording.tracks = [viewport, row]
        if let input { recording.inputs = [(input, "toggle")] }
        return recording
    }

    @Test func pinnedTailJumpAndSiblingLurch() {
        var jumps = [Float](repeating: 540, count: 20)
        jumps[6...8] = [577, 560, 548]
        #expect(contains(pinned(jumps, input: 6), "pinned-tail-jitter"))
        var ripple = [Float](repeating: 400, count: 20)
        ripple[8] -= 1
        #expect(contains(pinned(ripple), "pinned-tail-jitter"))
        let monotonic = (0..<20).map { 300 - Float(max(0, $0 - 5)) * 8 }
        #expect(!contains(pinned(monotonic, input: 6), "pinned-tail-jitter"))
        let noPin = pinned(ripple)
        noPin.scrollTracks = []
        #expect(!contains(noPin, "pinned-tail-jitter"))
        noPin.tracks[1].frames[8].1.stuck = 120
        #expect(contains(noPin, "pinned-tail-jitter"))
        noPin.loads = [8]
        #expect(!contains(noPin, "pinned-tail-jitter"))
    }

    private func fold(bodyY: Float, height: Float, scale: Float, opaque: Bool) -> MotionGateRecording {
        let recording = MotionGateRecording(size: (400, 600), hz: 120)
        recording.frames = 12
        let fold = MotionGateTrack(path: "fold")
        let header = MotionGateTrack(path: "fold/hdr", parent: 0)
        let body = MotionGateTrack(path: "fold/text", parent: 0, role: "text")
        var paint = MotionGatePaint(exactPx: scale * SIMD4<Float>(0, 28, 400, 56))
        if opaque { paint.colors[MotionGatePaint.cFill] = .white }
        for frame in 0..<recording.frames {
            fold.frames.append((frame, makeSnap(y: 0, height: Float(400 - frame * 20), flags: Flags.growing)))
            header.frames.append((frame, makeSnap(y: 28, height: 28, stuck: 120)))
            header.paint.append(paint)
            var sample = makeSnap(y: frame < 4 ? 60 : bodyY, height: frame < 4 ? 18 : height, flags: Flags.text)
            sample.textRect = sample.vis
            body.frames.append((frame, sample))
        }
        recording.tracks = [fold, header, body]
        return recording
    }

    @Test func foldHeaderClipsOpaqueContentAndCatchesCollisions() throws {
        let kind = "fold-header-overlap"
        #expect(contains(fold(bodyY: 26.5, height: 1.5, scale: 1, opaque: true), kind))
        let retina = fold(bodyY: 27.5, height: 0.5, scale: 2, opaque: true)
        let findings = motionGateCheck(retina).filter { $0.kind == kind }
        #expect(findings.count == 1)
        let first = try #require(findings.first)
        #expect(first.frame == 4 && first.detail.contains("1.00 px") && first.detail.contains("7 later frames"))
        #expect(!contains(fold(bodyY: 28, height: 18, scale: 2, opaque: true), kind))
        #expect(contains(fold(bodyY: 28, height: 18, scale: 2, opaque: false), kind))
        #expect(!contains(fold(bodyY: 56, height: 18, scale: 2, opaque: false), kind))
    }
}
