import Testing
import Rune

@Suite("Motion gate invariants")
struct MotionGateInvariantTests {
    @Test func onlyFailuresAreRecordedAndRepeatsCoalesceAtTheFirstFrame() throws {
        let rec = MotionGateRecording(size: (300, 200), hz: 60)
        rec.frames = 4
        rec.assertInvariant("root/hdr", ok: true, detail: "header stays visible")
        #expect(motionGateCheck(rec).allSatisfy { $0.kind != "invariant" })
        rec.assertInvariant("root/hdr", ok: false, detail: "header clipped above row")
        rec.frames = 5
        rec.assertInvariant("root/hdr", ok: false, detail: "header clipped above row")
        let failures = motionGateCheck(rec).filter { $0.kind == "invariant" }
        try #require(failures.count == 1)
        #expect(failures[0].frame == 3)
        #expect(failures[0].element == "root/hdr")
        #expect(failures[0].detail == "header clipped above row (and 1 later frames)")
    }

    @Test func fullUTF8KeysSeparateFailuresEvenWhenShortPathsAndDisplayTextMatch() {
        let rec = MotionGateRecording(size: (320, 180))
        rec.assertInvariant("a/pane/hdr", ok: false, detail: "café")
        rec.frames = 2
        rec.assertInvariant("b/pane/hdr", ok: false, detail: "café")
        rec.frames = 3
        rec.assertInvariant("a/pane/hdr", ok: false, detail: "cafe\u{301}")
        let failures = motionGateCheck(rec).filter { $0.kind == "invariant" }
        #expect(failures.map(\.frame) == [0, 1, 2])
        #expect(failures.map(\.element) == ["pane/hdr", "pane/hdr", "pane/hdr"])
        #expect(failures.map { $0.detail.utf8.count } == [5, 5, 6])
    }

    @Test @MainActor func runRecordsWithoutAddingSamplesAndFinishIsRepeatable() throws {
        let rt = Runtime(state: false, viewport: Vec2(180, 90)) { _, _ in
            col().sizeFull().key("root")
        }
        let run = MotionGateRun(rt, hz: 60)
        run.step()
        let before = run.rec.frames
        run.assertInvariant("root", ok: false, detail: "incorrect width")
        #expect(run.rec.frames == before)
        for _ in 0..<2 {
            let failures = run.finish().filter { $0.kind == "invariant" }
            try #require(failures.count == 1)
            #expect(failures[0].frame == before - 1)
            #expect(failures[0].element == "root")
            #expect(failures[0].detail == "incorrect width")
        }
    }
}
