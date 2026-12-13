import RuneMotion
import Testing
@testable import Rune

@Suite("Runecap ingestion and bounded viewer replay")
struct RunecapRewindDeltaTests {
    @Test func disallowedNamesAreAlsoRemovedFromAStaleClippedDescendant() throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(100, 80)) { hide, _ in
            let row: El<Bool> = el().key("leaf").size(20, 20).traceName("before-protection")
            return el().size(100, 80).key("root").child(
                el().size(30, 30).secure(hide).child(row.hidden(hide)))
        }
        let recorder = RewindRecorder()
        rt.rewindRecorder = recorder
        _ = rt.frame(at: 0)
        let old = recorder.snapshotClip()
        #expect(old.names.contains("before-protection"))
        rt.update { value, tx in value = true; tx.settle() }
        _ = rt.frame(at: 1)
        #expect(!recorder.snapshotClip().names.contains("before-protection"))
        let cap = Runecap.prepare(rt, clip: old, recorder: nil, seedIDs: nil, extraDeltas: nil,
                                  surfaceCounts: nil, presentedFrame: 2, options: .init())
        let payload = String(decoding: try cap.encoded().dropFirst(Runecap.headerLength), as: UTF8.self)
        #expect(!payload.contains("before-protection"))
    }

    @Test func viewerRejectsNewIdentitiesAtCapacityButCanUpdateOrDelete() {
        var cap = Runecap()
        let existing = Runecap.Quantized(2, 0, 20, 20, 1000)
        cap.timelineElements = (0..<Runecap.maxElements).map {
            .init(id: UInt32($0), initialQ: existing)
        }
        let newID = UInt32(Runecap.maxElements)
        let changed = Runecap.Quantized(45, 10, 100, 30, 950)
        cap.timelineFrames = [
            .init(relMS: 0, deltas: [
                .init(id: newID, mask: 31, values: changed),
                .init(id: 0, mask: 31, values: changed)
            ]),
            .init(relMS: 15, deltas: [
                .init(id: 0, mask: 0),
                .init(id: newID, mask: 31, values: changed)
            ])
        ]
        let index = CaptureAnalysis(cap)
        let first = index.frameElements(0)
        #expect(first.count == Runecap.maxElements)
        #expect(first.first?.shot == changed)
        #expect(first.last?.id == newID - 1)
        let next = index.frameSnapshot(1)
        #expect(next.elements.count == Runecap.maxElements)
        #expect(next.elements.last?.id == newID)
        #expect(next.elements.last?.shot == changed)
    }

    @Test func malformedNumberOffsetsAreRelativeToThePayload() throws {
        for (value, message) in [
            ("01", "leading zero in JSON number"), ("-00", "leading zero in JSON number"),
            ("1.", "invalid fraction in JSON number"), ("1e-", "invalid exponent in JSON number"),
            ("@", "expected JSON number")
        ] {
            let bytes = [UInt8](repeating: 0, count: Runecap.headerLength) + Array("   \(value)".utf8)
            var reader = try RunecapJSONReader(bytes[Runecap.headerLength...])
            #expect(throws: RunecapError.invalidPayload("\(message) at byte 3")) { try reader.double() }
        }
        var reader = try RunecapJSONReader(Array("1   ]".utf8)[...])
        let value = try reader.double()
        #expect(value == 1)
        #expect(throws: RunecapError.invalidPayload("trailing characters after JSON payload at byte 4")) {
            try reader.finish()
        }
    }
}
