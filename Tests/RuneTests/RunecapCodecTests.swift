import Foundation
import RuneRef
import Testing
@testable import Rune

/// Port of Rust Rune's synthetic_capture. Hashes below were generated with
/// encode_runecap at eb55b61a1, including the byte budget and BLAKE3 header.
private func syntheticRunecap(nodes: Int = 3, frames: Int = 6, changes: Int = 2, intervals: Int = 15) -> Runecap {
    var cap = Runecap()
    cap.identity.runeVersion = "0.0.1"
    cap.identity.targetOS = "linux"
    cap.identity.targetArch = "x86_64"
    cap.identity.viewportPt = SIMD2(1_280, 800)
    cap.identity.deviceScale = 2
    cap.identity.darkSystem = true
    cap.identity.commitRevision = 42
    cap.identity.presentedFrame = UInt64(frames)
    cap.identity.buildID = "quote\"slash\\ctrl\n\t\u{01}uni\u{2028}ok🧑‍🧑‍🧒"
    cap.coverage.observedFrames = UInt64(frames)
    cap.coverage.retainedFrames = UInt32(frames)
    cap.coverage.observedWindowSecs = Double(frames) / 60
    cap.coverage.observedElements = UInt64(nodes)
    cap.coverage.retainedElements = UInt32(nodes)
    cap.coverage.observedSemanticNodes = UInt64(nodes)
    cap.coverage.retainedSemanticNodes = UInt32(nodes)
    cap.coverage.observedIntervals = UInt64(intervals)
    cap.coverage.retainedIntervals = UInt32(intervals)
    cap.semantic.revision = 42
    for i in 0..<nodes {
        let id = UInt32(i + 1)
        let name = id <= 4 ? "node_\(id)" : nil
        cap.semantic.nodes.append(.init(id: id, parent: id > 1 ? 1 : nil, role: "box", staticName: name,
                                         rectQ: SIMD4(Int32(id) * 100, 200, 8_000, 2_400)))
        cap.timelineElements.append(.init(id: id, staticName: name, initialQ: .init(Int32(id) * 100, 0, 8_000, 2_400, 1_000)))
    }
    for i in 0..<frames {
        let relMS = (-Double(frames - 1 - i) * 16.67 * 100).rounded() / 100
        var frame = Runecap.TimelineFrame(relMS: relMS, deltas: [])
        for j in 0..<changes {
            let id = UInt32((i + j) % max(1, nodes) + 1)
            let q = Runecap.Quantized(Int32(id) * 100 + Int32(i), Int32(i * 10 + j), 0, 0, 0)
            frame.deltas.append(.init(id: id, mask: 3, values: q))
        }
        cap.timelineFrames.append(frame)
    }
    for i in 0..<intervals {
        cap.frameIntervals.append(.init(frameIndex: UInt64(i + 1), dtMS: i + 5 == intervals ? 64.5 : 16.67))
    }
    var counts = Runecap.SurfaceCounts()
    counts.redraws = 100
    counts.unpaced = 2
    counts.presents = 98
    counts.skipped = 1
    counts.configures = 3
    cap.surfaceCounts = counts
    return cap
}

@Suite struct RunecapCodecTests {
    @Test func rustGoldenEnvelope() throws {
        var cap = syntheticRunecap()
        cap.observedEvents = [.init(frameIndex: 3, kind: .resized(width: 128, height: 320))]
        cap.timelineFrames[2].deltas[0].jump = true
        cap.semantic.nodes[0].flags = .init(.focusVisible, expanded: false, level: 3)
        cap.semanticDeltas = [Runecap.SemanticSnapshot().diff(to: cap.semantic)]
        cap.perfObservations = [.init(frameIndex: 2, kind: "jank", valueMS: 0.000015, detailCode: "slow")]
        cap.unsupportedFeatures = [.init(feature: "surface", count: 2, sampleCaptureID: 4)]
        let bytes = try cap.encode()
        #expect(bytes.count == 3_171)
        #expect(Blake3.hashHex(bytes) == "65a21bfe58e7fa8e8a40c40a6b14988ba8de7c4107fc65668156ad4a5d204126")
        let header = try Runecap.readHeader(bytes)
        #expect(header.isPrivacyStrict && !header.isTruncated)
        #expect(header.frameCount == 6 && header.semanticDeltaCount == 1)
        let decoded = try Runecap.decode(bytes)
        #expect(decoded == cap)
        #expect(try decoded.encoded() == bytes)
        #expect(decoded.timelineFrames.last?.relMS.sign == .minus)
        #expect(decoded.firstBadFrame()?.reason.jumpElement == 3)
    }

    @Test func trimsOnlyOldestGeometryAndFoldsState() throws {
        var cap = syntheticRunecap(nodes: 80, frames: 180, changes: 15, intervals: 150)
        let original = CaptureAnalysis(cap)
        let bytes = try cap.encode(maxBytes: 32_768)
        #expect(Blake3.hashHex(bytes) == "43067f77417449596d51f2999647755dbc8f1e0a5aa64eef2d96a227bcb2bca7")
        #expect(bytes.count == 32_684 && cap.truncation.encodedBytes == bytes.count)
        #expect(cap.truncation.reasons == [.timelineBudget])
        #expect(cap.timelineFrames.count == 56 && cap.frameIntervals.count == 150)
        #expect(cap.coverage.droppedOldestFrames == 124)
        let decoded = try CaptureAnalysis(bytes: bytes)
        #expect(decoded.frameElements(0) == original.frameElements(124))
        #expect(decoded.frameElements(55) == original.frameElements(179))
        #expect(decoded.localFrameIndex(123) == nil)
        #expect(decoded.localFrameIndex(124) == 0)
        #expect(decoded.observedFrameIndex(55) == 179)
    }

    @Test func smallestBudgetIntervalsAndExactMinimum() throws {
        var cap = syntheticRunecap(nodes: 3, frames: 10, changes: 2, intervals: 1_024)
        let bytes = try cap.encode(maxBytes: 4_096)
        #expect(Blake3.hashHex(bytes) == "ef21a104a0e5e0cca72490f9e752d5ed00701b7e7fcf636855ba150c120f95f3")
        #expect(cap.truncation.reasons == [.timelineBudget, .semanticNodesBudget, .intervalsBudget])
        #expect(cap.timelineFrames.isEmpty && cap.semantic.nodes.isEmpty)
        #expect(cap.frameIntervals.last?.frameIndex == 1_024)
        #expect(try Runecap.decode(bytes) == cap)
        let empty = syntheticRunecap(nodes: 0, frames: 0, changes: 0, intervals: 0)
        #expect(try Blake3.hashHex(empty.encoded()) == "c7831cbf9da6e88181ef07c4b8e9b1033b08bdeaa3dd04a22f2a8d448e507fa6")
        do {
            _ = try empty.encoded(maxBytes: 512)
            Issue.record("The minimum bundle cannot fit within 512 bytes")
        } catch RunecapError.budgetTooSmall(let required, let limit) {
            #expect(required > 512 && limit == 512)
        }
    }

    @Test func rejectsHeadersAndPayloadCorruption() throws {
        let bytes = try syntheticRunecap().encoded()
        #expect(throws: RunecapError.truncatedHeader(actual: 5)) { try Runecap.decode(Array(bytes.prefix(5))) }
        for (offset, error) in [(0, RunecapError.badMagic), (8, .unsupportedVersion(0)),
                                (11, .unknownFlags(256)), (32, .nonZeroReserved(1)), (36, .checksumMismatch),
                                (bytes.count - 1, .checksumMismatch)] {
            var corrupt = bytes
            corrupt[offset] ^= 1
            #expect(throws: error) { try Runecap.decode(corrupt) }
        }
        #expect(throws: RunecapError.self) { try Runecap.decode(bytes, maxBytes: bytes.count - 1) }
        #expect(throws: RunecapError.self) { try Runecap.decode(bytes + [0]) }
        for offset in [12, 16, 20, 24, 28] {
            var corrupt = bytes
            corrupt[offset + 3] = 255
            #expect(throws: RunecapError.self) { try Runecap.readHeader(corrupt) }
        }
    }

    @Test func craftedValidChecksumsAndUnknownKeys() throws {
        let original = try syntheticRunecap().encoded()
        let json = String(decoding: original.dropFirst(Runecap.headerLength), as: UTF8.self)
        func pack(_ text: String) -> [UInt8] {
            let payload = Array(text.utf8)
            var prefix = Array(original.prefix(36))
            for i in 0..<4 { prefix[12 + i] = UInt8(truncatingIfNeeded: payload.count >> (8 * i)) }
            return prefix + Blake3.hash(prefix + payload) + payload
        }
        let withUnknown = #"{"future":{"k":[true,3.5,null,"\ud83d\ude00"]},"# + json.dropFirst()
        #expect(try Runecap.decode(pack(withUnknown)) == Runecap.decode(original))
        for text in [
            #"{"schemaVersion":1,"# + json.dropFirst(),
            json + "  {}",
            json.replacingOccurrences(of: "[1,3,0,[100,0]]", with: "[1,31,0,[100,0]]"),
            json.replacingOccurrences(of: "[1,3,0,[100,0]]", with: "[4294967295,3,0,[100,0]]"),
            json.replacingOccurrences(of: "[1,3,0,[100,0]]", with: "[1,3,0,[2147483648,0]]"),
            json.replacingOccurrences(of: "node_1", with: #"\ud800"#),
            #"{"future":"# + String(repeating: "[", count: 200) + String(repeating: "]", count: 200) + "," + json.dropFirst()
        ] {
            #expect(throws: RunecapError.self) { try Runecap.decode(pack(text)) }
        }
    }

    @Test func semanticDiffAndStrictNames() throws {
        let expected = syntheticRunecap()
        var actual = expected
        actual.semantic.revision += 1
        actual.semantic.nodes[0].flags.bits.insert(.busy)
        actual.semantic.nodes[0].staticName = "counter"
        actual.semantic.nodes[0].rectQ.x += 2
        let diff = expected.semantic.diff(to: actual.semantic)
        #expect(diff.baseRevision == 42 && diff.revision == 43)
        #expect(diff.updated.first?.changedFields == ["static_name", "rect", "flags"])
        #expect(expected.compareSemantic(actual)?.kind == "updated")
        actual.semantic.nodes.remove(at: 1)
        #expect(expected.compareSemantic(actual)?.captureID == 2)
        let allow = Runecap.PrivacyPolicy.allowlist(keys: ["café"])
        #expect(allow.filterName(secure: false, traceName: nil, key: "café").name == "café")
        #expect(allow.filterName(secure: true, traceName: "credentials", key: "café").name == nil)
        #expect(!allow.allowsKey("cafe\u{301}"))
        #expect(Runecap.PrivacyPolicy.strict.filterName(secure: false, traceName: nil, key: "email").omitted)
    }
}
