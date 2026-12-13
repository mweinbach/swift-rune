import Foundation

extension Runecap.SemanticSnapshot {
    /// Deltas use only local capture IDs and the six v1 allowlisted fields.
    public func diff(to next: Self) -> Runecap.SemanticDelta {
        var previous: [UInt32: Runecap.SemanticNode] = [:]
        previous.reserveCapacity(nodes.count)
        for node in nodes { previous[node.id] = node }
        let nextIDs = Set(next.nodes.map(\.id))
        var delta = Runecap.SemanticDelta(baseRevision: revision, revision: next.revision)
        for node in next.nodes {
            guard let old = previous[node.id] else {
                delta.added.append(node)
                continue
            }
            var fields: [String] = []
            if node.parent != old.parent { fields.append("parent") }
            if !node.role.utf8.elementsEqual(old.role.utf8) { fields.append("role") }
            if !Self.sameName(node.staticName, old.staticName) { fields.append("static_name") }
            if node.rectQ != old.rectQ { fields.append("rect") }
            if node.opacityQ != old.opacityQ { fields.append("opacity") }
            if node.flags != old.flags { fields.append("flags") }
            if !fields.isEmpty { delta.updated.append(.init(node: node, changedFields: fields)) }
        }
        for node in nodes where !nextIDs.contains(node.id) { delta.removed.append(node.id) }
        return delta
    }

    private static func sameName(_ a: String?, _ b: String?) -> Bool {
        if let a, let b { return a.utf8.elementsEqual(b.utf8) }
        return a == nil && b == nil
    }

    public func firstDivergence(from actual: Self) -> Runecap.SemanticDivergence? {
        let delta = diff(to: actual)
        if let id = delta.removed.first {
            return .init(expectedRevision: revision, actualRevision: actual.revision, kind: "removed", captureID: id,
                         staticName: nodes.first(where: { $0.id == id })?.staticName, changedFields: [],
                         detail: "Capture node #\(id) is missing")
        }
        if let node = delta.added.first {
            return .init(expectedRevision: revision, actualRevision: actual.revision, kind: "added", captureID: node.id,
                         staticName: node.staticName, changedFields: [],
                         detail: "Unexpected capture node #\(node.id) (\(Runecap.escaped(node.role)))")
        }
        guard let update = delta.updated.first else { return nil }
        return .init(expectedRevision: revision, actualRevision: actual.revision, kind: "updated", captureID: update.node.id,
                     staticName: update.node.staticName, changedFields: update.changedFields,
                     detail: "Capture node #\(update.node.id) changed \(update.changedFields.joined(separator: ", "))")
    }
}

extension Runecap {
    public struct SemanticDivergence: Sendable, Equatable {
        public let expectedRevision: UInt64
        public let actualRevision: UInt64
        public let kind: String
        public let captureID: UInt32
        public let staticName: String?
        public let changedFields: [String]
        public let detail: String
    }

    public func compareSemantic(_ actual: Runecap) -> SemanticDivergence? {
        semantic.firstDivergence(from: actual.semantic)
    }

    public struct Finding: Sendable, Equatable {
        public enum Reason: Sendable, Equatable {
            case geometryJump(maxJumpPt: Float, elementIDs: [UInt32])
            case intervalSpike(intervalMS: Float, medianMS: Float)
            case perfObservation(kind: String, valueMS: Float?, detailCode: String)

            var priority: Int {
                switch self {
                case .geometryJump: 0
                case .intervalSpike: 1
                case .perfObservation: 2
                }
            }

            public var jumpElement: UInt32? {
                if case .geometryJump(_, let ids) = self { return ids.first }
                return nil
            }

            public var shortLabel: String {
                switch self {
                case .geometryJump(let distance, let ids):
                    return String(format: "jump %.1f pt (%d)", distance, ids.count)
                case .intervalSpike(let ms, let median):
                    return String(format: "spike %.1f ms (med %.1f ms)", ms, median)
                case .perfObservation(let kind, let ms, _):
                    return "perf \(Runecap.escaped(kind))" + (ms.map { String(format: " (%.1f ms)", $0) } ?? "")
                }
            }
        }

        public let observedFrame: UInt64
        public let retainedFrame: Int?
        public let relMS: Double?
        public let reason: Reason
    }

    public struct Summary: Sendable, Equatable {
        public let retainedFrames: Int
        public let droppedFrames: UInt64
        public let timelineElements: Int
        public let semanticNodes: Int
        public let semanticRevision: UInt64
        public let truncated: Bool
        public let medianIntervalMS: Float?
        public let maxIntervalMS: Float?
        public let idleGapCount: Int
        public let jumpFrameCount: Int
        public let unsupportedFeatureCount: Int
        public let firstBadFrame: Finding?
    }

    public func observedFrameIndex(_ local: Int) -> UInt64 {
        var index = coverage.droppedOldestFrames
        index.addClamped(local)
        return index
    }

    public func localFrameIndex(_ observed: UInt64) -> Int? {
        guard observed >= coverage.droppedOldestFrames,
              let index = Int(exactly: observed - coverage.droppedOldestFrames),
              timelineFrames.indices.contains(index) else { return nil }
        return index
    }

    public func intervalStatsMS() -> (median: Float, max: Float)? {
        let active = frameIntervals.lazy.map(\.dtMS)
            .filter { $0.isFinite && $0 >= 0 && $0 < Self.idleGapThresholdMS }.sorted()
        guard let maximum = active.last else { return nil }
        return (active[active.count / 2], maximum)
    }

    public var idleGapCount: Int {
        frameIntervals.count { $0.dtMS.isFinite && $0.dtMS >= Self.idleGapThresholdMS }
    }

    func initialState() -> [UInt32: Quantized] {
        var state: [UInt32: Quantized] = [:]
        state.reserveCapacity(timelineElements.count)
        for element in timelineElements where element.initialQ != nil {
            state[element.id] = element.initialQ
        }
        return state
    }

    func telemetryFindings() -> [Finding] {
        var results: [Finding] = []
        func add(_ frameIndex: UInt64, reason: Finding.Reason) {
            let frame = localFrameIndex(frameIndex)
            results.append(.init(observedFrame: frameIndex, retainedFrame: frame,
                                 relMS: frame.map { timelineFrames[$0].relMS }, reason: reason))
        }
        if let stats = intervalStatsMS() {
            let threshold = max(25, stats.median * 2.5)
            for sample in frameIntervals where sample.dtMS > threshold && sample.dtMS < Self.idleGapThresholdMS {
                add(sample.frameIndex, reason: .intervalSpike(intervalMS: sample.dtMS, medianMS: stats.median))
            }
        }
        for observation in perfObservations {
            add(UInt64(observation.frameIndex), reason: .perfObservation(kind: observation.kind,
                valueMS: observation.valueMS, detailCode: observation.detailCode))
        }
        return results
    }

    public func firstBadFrame() -> Finding? {
        var best = telemetryFindings().min { $0.observedFrame < $1.observedFrame }
        var state = initialState()
        for (index, frame) in timelineFrames.enumerated() {
            let observed = observedFrameIndex(index)
            if let best, observed > best.observedFrame { break }
            var ids: [UInt32] = []
            var seen: Set<UInt32> = []
            var distance: Float = 0
            for delta in frame.deltas {
                let previous = state[delta.id]
                let next = delta.applying(to: previous)
                state[delta.id] = next
                guard delta.jump, let next else { continue }
                if seen.insert(delta.id).inserted { ids.append(delta.id) }
                if let previous { distance = max(distance, previous.edgeDistance(to: next)) }
            }
            if !ids.isEmpty {
                best = Finding(observedFrame: observed, retainedFrame: index, relMS: frame.relMS,
                               reason: .geometryJump(maxJumpPt: distance, elementIDs: ids))
                break
            }
        }
        return best
    }

    public func summarize() -> Summary {
        let stats = intervalStatsMS()
        return Summary(retainedFrames: timelineFrames.count, droppedFrames: coverage.droppedOldestFrames,
                       timelineElements: timelineElements.count, semanticNodes: semantic.nodes.count,
                       semanticRevision: semantic.revision, truncated: truncation.truncated,
                       medianIntervalMS: stats?.median, maxIntervalMS: stats?.max, idleGapCount: idleGapCount,
                       jumpFrameCount: timelineFrames.count { $0.deltas.contains(where: \.jump) },
                       unsupportedFeatureCount: unsupportedFeatures.count, firstBadFrame: firstBadFrame())
    }

    public static func escaped(_ raw: String) -> String {
        var out = ""
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 9: out += "\\t"
            case 10: out += "\\n"
            case 13: out += "\\r"
            case 0...31, 127...159: out += "\\u{\(String(scalar.value, radix: 16))}"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    public func formatSummary() -> String {
        let summary = summarize()
        let excluded = privacy.omitted
        let label = identity.buildID.map { Self.escaped($0) } ?? "none"
        let viewport = String(format: "%.1fx%.1f pt @ %.2fx", identity.viewportPt.x, identity.viewportPt.y, identity.deviceScale)
        var lines = [
            "# Observed Diagnostic Capture (.runecap v\(schemaVersion))",
            "- \(Self.escaped(captureKind)), exact replay supported \(exactReplaySupported)",
            "- Rune \(Self.escaped(identity.runeVersion)) on \(Self.escaped(identity.targetOS))/\(Self.escaped(identity.targetArch)) (build \(label))",
            "- \(viewport), frame \(identity.presentedFrame), semantic revision \(identity.commitRevision)",
            "- Privacy \(Self.escaped(privacy.mode)), strict checks \(privacy.isStrict)",
            "- Omitted \(excluded.unmarkedKeys) unmarked keys, \(excluded.imeTextEvents) IME events, \(excluded.keyEvents) key events, \(excluded.secureEvents) secure events, \(excluded.secureNodes) secure nodes, \(excluded.externalPayloads) external payloads",
            "- \(truncation.encodedBytes) / \(truncation.byteBudget) bytes, truncated \(truncation.truncated)",
            "- Retained \(summary.retainedFrames)/\(coverage.observedFrames) frames (\(summary.droppedFrames) dropped oldest), \(summary.semanticNodes)/\(coverage.observedSemanticNodes) semantic nodes, \(semanticDeltas.count)/\(coverage.observedSemanticDeltas) deltas"
        ]
        if !truncation.reasons.isEmpty {
            lines.append("- Truncation reasons \(truncation.reasons.map(\.rawValue).joined(separator: ", "))")
        }
        if let median = summary.medianIntervalMS, let maximum = summary.maxIntervalMS {
            lines.append(String(format: "- Median %.2f ms, max %.2f ms (%d samples, %d idle gaps)", median,
                                maximum, frameIntervals.count, summary.idleGapCount))
        }
        if let bad = summary.firstBadFrame {
            let t = bad.relMS.map { String(format: "%.2f ms", $0) } ?? "evicted"
            lines.append("- First observed bad frame #\(bad.observedFrame) (\(t)) — \(bad.reason.shortLabel)")
        } else {
            lines.append("- No suspicious frames detected")
        }
        for item in unsupportedFeatures {
            let id = item.sampleCaptureID.map { ", sample node #\($0)" } ?? ""
            lines.append("- Unsupported \(Self.escaped(item.feature)) (\(item.count)\(id))")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

extension Runecap.Quantized {
    // Perform edge addition in 64 bits to avoid trapping on malicious i32 extremes.
    func edgeDistance(to other: Self) -> Float {
        func edges(_ r: SIMD4<Int32>) -> SIMD4<Int32> {
            .init(r.x, r.y, Int32(clamping: Int64(r.x) + Int64(r.z)), Int32(clamping: Int64(r.y) + Int64(r.w)))
        }
        let a = edges(rect), b = edges(other.rect)
        var maximum: Float = 0
        for i in 0..<4 {
            maximum = max(maximum, Float(abs(Int64(a[i]) - Int64(b[i]))) / 100)
        }
        return maximum
    }
}
