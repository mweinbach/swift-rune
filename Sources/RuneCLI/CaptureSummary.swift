import Foundation
import Rune
import RunePreview

struct CaptureFile {
    let capture: Runecap
    let header: Runecap.Header
    let count: Int

    init(path: String) throws {
        let bytes = try readFileBounded(URL(fileURLWithPath: path), limit: UInt64(Runecap.maxDecodeBytes))
        count = bytes.count
        do {
            header = try Runecap.readHeader(bytes)
            capture = try Runecap.decode(bytes)
        } catch {
            throw CLIError("\(path): \(error)")
        }
    }

    var firstBadFrame: [String: Any]? {
        guard let bad = capture.firstBadFrame() else { return nil }
        var result: [String: Any] = ["frameIndex": bad.observedFrame, "relMs": CLIJSON.optional(bad.relMS)]
        switch bad.reason {
        case let .geometryJump(_, ids):
            result["kind"] = "geometry_jump"
            result["elementIds"] = ids
        case let .intervalSpike(dt, median):
            result["kind"] = "frame_interval_spike"
            result["intervalMs"] = Double(dt)
            result["medianMs"] = Double(median)
        case let .perfObservation(kind, value, detail):
            result["kind"] = "perf_observation"
            result["observationKind"] = kind
            result["valueMs"] = CLIJSON.optional(value.map(Double.init))
            result["detailCode"] = detail
        }
        return result
    }

    private var identity: [String: Any] {
        let item = capture.identity
        return [
            "runeVersion": item.runeVersion, "targetOs": item.targetOS, "targetArch": item.targetArch,
            "viewportPt": [Double(item.viewportPt.x), Double(item.viewportPt.y)],
            "deviceScale": Double(item.deviceScale), "darkSystem": item.darkSystem,
            "reducedMotion": item.reducedMotion, "commitRevision": item.commitRevision,
            "presentedFrame": item.presentedFrame, "windowLabel": CLIJSON.optional(item.windowLabel),
            "buildId": CLIJSON.optional(item.buildID),
        ]
    }

    private var privacy: [String: Any] {
        let item = capture.privacy, excluded = item.omitted
        return [
            "mode": item.mode, "rawTextExcluded": item.rawTextExcluded,
            "dynamicKeysExcluded": item.dynamicKeysExcluded, "secureInputExcluded": item.secureInputExcluded,
            "imeTextEventsExcluded": item.imeTextEventsExcluded, "externalEffectsExcluded": item.externalEffectsExcluded,
            "omitted": ["imeTextEvents": excluded.imeTextEvents, "keyEvents": excluded.keyEvents,
                        "secureEvents": excluded.secureEvents, "unmarkedKeys": excluded.unmarkedKeys,
                        "secureNodes": excluded.secureNodes, "externalPayloads": excluded.externalPayloads],
        ]
    }

    private var coverage: [String: Any] {
        let c = capture.coverage
        return [
            "observedFrames": c.observedFrames, "retainedFrames": c.retainedFrames,
            "droppedOldestFrames": c.droppedOldestFrames, "observedWindowSecs": c.observedWindowSecs,
            "retainedWindowSecs": c.retainedWindowSecs, "observedElements": c.observedElements,
            "retainedElements": c.retainedElements, "observedSemanticNodes": c.observedSemanticNodes,
            "retainedSemanticNodes": c.retainedSemanticNodes, "droppedSemanticNodes": c.droppedSemanticNodes,
            "observedSemanticDeltas": c.observedSemanticDeltas, "retainedSemanticDeltas": c.retainedSemanticDeltas,
            "droppedSemanticDeltas": c.droppedSemanticDeltas, "observedIntervals": c.observedIntervals,
            "retainedIntervals": c.retainedIntervals, "droppedIntervals": c.droppedIntervals,
            "observedPerfObservations": c.observedPerfObservations, "retainedPerfObservations": c.retainedPerfObservations,
            "droppedPerfObservations": c.droppedPerfObservations, "observedEvents": c.observedEvents,
            "retainedEvents": c.retainedEvents, "droppedEvents": c.droppedEvents,
        ]
    }

    private var unsupported: [[String: Any]] {
        capture.unsupportedFeatures.map {
            ["feature": $0.feature, "count": $0.count, "sampleId": CLIJSON.optional($0.sampleCaptureID)]
        }
    }

    func inspect(json: Bool) throws -> String {
        let t = capture.truncation
        if json {
            let truncation: [String: Any] = ["truncated": t.truncated, "byteBudget": t.byteBudget,
                                             "encodedBytes": t.encodedBytes, "reasons": t.reasons.map(\.rawValue)]
            let output: [String: Any] = [
                "version": header.version, "bytes": count,
                "privacyStrict": header.isPrivacyStrict, "truncated": header.isTruncated,
                "identity": identity, "privacy": privacy, "coverage": coverage, "truncation": truncation,
                "unsupportedFeatures": unsupported, "firstBadFrame": CLIJSON.optional(firstBadFrame),
            ]
            return try CLIJSON.encode(output)
        }
        let id = capture.identity, c = capture.coverage
        func escape(_ value: String) -> String { CLIJSON.terminal(value) }
        func number(_ value: Float) -> String {
            let text = String(value)
            return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        }
        let reasons = try CLIJSON.encode(t.reasons.map(\.rawValue), pretty: false)
        let bad = try firstBadFrame.map { try CLIJSON.encode($0, pretty: false) } ?? "none detected"
        var lines = [
            "Observed Diagnostic Capture (.runecap v\(header.version), \(count) bytes)",
            "  kind: \(escape(capture.captureKind)) | exact_replay_supported: \(capture.exactReplaySupported)",
            "  build: rune \(escape(id.runeVersion)) (\(escape(id.targetOS))/\(escape(id.targetArch))) build_id=\(escape(id.buildID ?? "none"))",
            "  viewport: \(number(id.viewportPt.x))x\(number(id.viewportPt.y)) pt @ \(number(id.deviceScale))x | frame \(id.presentedFrame) | semantic revision \(id.commitRevision)",
            "  privacy: \(escape(capture.privacy.mode)) (strict_header=\(header.isPrivacyStrict))",
            "  truncated: \(header.isTruncated) (budget=\(t.byteBudget) bytes, reasons=\(escape(reasons)))",
            "  coverage: frames=\(c.retainedFrames)/\(c.observedFrames) (dropped_oldest=\(c.droppedOldestFrames)), intervals=\(c.retainedIntervals)/\(c.observedIntervals), semantic_nodes=\(c.retainedSemanticNodes)/\(c.observedSemanticNodes), deltas=\(c.retainedSemanticDeltas)/\(c.observedSemanticDeltas)",
            "  first_bad_frame: \(escape(bad))",
        ]
        if !capture.unsupportedFeatures.isEmpty {
            lines.append("  unsupported_features: \(escape(try CLIJSON.encode(unsupported, pretty: false)))")
        }
        return lines.joined(separator: "\n")
    }

    func diff(_ other: Self, json: Bool) throws -> String {
        let difference = SemanticDiff.compare(capture.semantic, other.capture.semantic)
        let response: String
        if json {
            let result: [String: Any] = [
                "matched": difference == nil, "divergence": CLIJSON.optional(difference?.json),
                "baseFirstBadFrame": CLIJSON.optional(firstBadFrame),
                "otherFirstBadFrame": CLIJSON.optional(other.firstBadFrame),
            ]
            response = try CLIJSON.encode(result)
        } else if let d = difference {
            response = "DIVERGED (expected rev \(d.expectedRevision), actual rev \(d.actualRevision)): \(CLIJSON.terminal(d.detail))"
        } else {
            response = "MATCHED: allowlisted semantic trees are identical."
        }
        if difference != nil { throw CLIError("", code: 4, output: response) }
        return response
    }
}
