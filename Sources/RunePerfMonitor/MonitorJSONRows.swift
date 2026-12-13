import Rune

private typealias JSON = MonitorJSON

extension RollingWindowSummary {
    var captureJSON: String {
        var out = #"{ "samples": \#(samples), "breaches": \#(breaches)"#
        out += #", "p50": \#(JSON.range(p50)), "p95": \#(JSON.range(p95))"#
        out += #", "p99": \#(JSON.range(p99)), "p995": \#(JSON.range(p995))"#
        out += #", "meanMs": \#(JSON.ms(meanUs)), "maxMs": \#(JSON.ms(maxUs))"#
        out += #", "inputToFrameP95Ms": \#(JSON.ms(inputToFrameP95Us)), "meanAllocBytes": \#(JSON.number(meanAllocBytes))"#
        return out + #", "dominantBreachStage": \#(JSON.quote(dominantBreachStage)) }"#
    }
}

extension FastPathsReport {
    var captureJSON: String {
        let r = remount, b = r.blockers
        let c = b.crossBoundaryReasons
        var out = #"""
        {
            "remount": {
              "observedSamples": \#(r.observedSamples),
              "intervalResets": \#(r.intervalResets),
              "bounded": \#(r.bounded),
              "blocked": \#(r.blocked),
              "classified": \#(r.classified),
              "boundedRate": \#(JSON.number(r.boundedRate)),
              "blockers": { "multiOrItems": \#(b.multiOrItems), "sizingOrEpoch": \#(b.sizingOrEpoch), "scrollport": \#(b.scrollport), "boundaryStyle": \#(b.boundaryStyle), "interiorHazard": \#(b.interiorHazard), "crossBoundary": \#(b.crossBoundary), "postCheck": \#(b.postCheck) },
              "crossBoundaryReasons": { "layoutRead": \#(c.layoutRead), "scrollportState": \#(c.scrollportState), "exteriorHazard": \#(c.exteriorHazard), "interiorHazard": \#(c.interiorHazard), "ancestorHazard": \#(c.ancestorHazard), "overlayPortal": \#(c.overlayPortal), "shadowCheck": \#(c.shadowCheck) }
            }
        """#
        if let u = upload {
            let q = u.rejectReasons
            out += #"""
            ,
                "upload": {
                  "observedSamples": \#(u.observedSamples),
                  "intervalResets": \#(u.intervalResets),
                  "writeCalls": \#(u.writeCalls),
                  "prefixHits": \#(u.prefixHits),
                  "prefixFallbacks": \#(u.prefixFallbacks),
                  "candidateCalls": \#(u.candidateCalls),
                  "noCandidateCalls": \#(u.noCandidateCalls),
                  "patchedCalls": \#(u.patchedCalls),
                  "candidateHitRate": \#(JSON.number(u.candidateHitRate)),
                  "writeCallHitRate": \#(JSON.number(u.writeCallHitRate)),
                  "skippedPrefixInstances": \#(u.skippedPrefixInstances),
                  "skippedPrefixBytes": \#(u.skippedPrefixBytes),
                  "scannedInstances": \#(u.scannedInstances),
                  "scannedBytes": \#(u.scannedBytes),
                  "comparedInstances": \#(u.comparedInstances),
                  "proofComparedInstances": \#(u.proofComparedInstances),
                  "uploadedSpans": \#(u.uploadedSpans),
                  "uploadedInstances": \#(u.uploadedInstances),
                  "uploadedBytes": \#(u.uploadedBytes),
                  "rejectReasons": { "noShadowBaseline": \#(q.noShadowBaseline), "streamOrPaintMismatch": \#(q.streamOrPaintMismatch), "deviceOrBufferChanged": \#(q.deviceOrBufferChanged), "atlasEpochChanged": \#(q.atlasEpochChanged), "imageEpochChanged": \#(q.imageEpochChanged), "surfaceOrEnvChanged": \#(q.surfaceOrEnvChanged), "layerOrEffectActive": \#(q.layerOrEffectActive), "guardMismatch": \#(q.guardMismatch) }
                }
            """#
        }
        if let d = damage {
            let r = d.wholeReasons
            out += #"""
            ,
                "damage": {
                  "observedSamples": \#(d.observedSamples),
                  "intervalResets": \#(d.intervalResets),
                  "partialFrames": \#(d.partialFrames),
                  "wholeFrames": \#(d.wholeFrames),
                  "totalFrames": \#(d.totalFrames),
                  "partialRate": \#(JSON.number(d.partialRate)),
                  "meanDamagePct": \#(JSON.number(d.meanDamagePct)),
                  "wholeReasons": { "mostChanged": \#(r.mostChanged), "manyChanged": \#(r.manyChanged), "reordered": \#(r.reordered), "layerOrEffect": \#(r.layerOrEffect), "surfaceForcesWhole": \#(r.surfaceForcesWhole), "keptBehindOrInit": \#(r.keptBehindOrInit), "glyphAtlas": \#(r.glyphAtlas), "image": \#(r.image), "retainedPose": \#(r.retainedPose), "other": \#(r.other) }
                }
            """#
        }
        return out + "\n  }"
    }
}

extension MemoryRow {
    var captureJSON: String {
        var out = "[\(JSON.ms(atUsSigned)),\(JSON.integer(rss)),\(JSON.integer(footprint)),\(JSON.integer(commit))"
        out += ",\(JSON.integer(heapLive)),\(JSON.integer(rssPeak)),\(JSON.integer(footprintPeak))"
        return out + ",\(JSON.integer(anonRss))]"
    }
}

private extension OwnerResidency {
    func json(domain: MemoryDomain? = nil) -> String {
        var out = "{ "
        if let domain { out += "\"domain\": \"\(domain.rawValue)\", " }
        out += #""allocated": \#(allocatedBytes), "used": \#(usedBytes), "pinned": \#(pinnedBytes)"#
        out += #", "evictable": \#(evictableBytes), "inFlight": \#(inFlightBytes), "allocations": \#(allocations) }"#
        return out
    }
}

extension WindowResidency {
    func captureJSON(layerPools: LayerSurfacePools?) -> String {
        var out = #"""
        {
              "deviceEpoch": \#(deviceEpoch),
              "windowId": \#(windowID),
              "gpuLogical": \#(gpuLogicalTotals.json()),
              "cpuHeap": \#(cpuHeapTotals.json()),
              "owners": {
        """#
        for (i, owner) in ResourceOwner.allCases.enumerated() {
            out += i == 0 ? "\n        " : ",\n        "
            out += "\"\(owner.rawValue)\": \(self[owner].json(domain: owner.domain))"
        }
        out += "\n      }"
        if let layerPools {
            out += ",\n      \"layerPools\": {"
            var empty = true
            for key in LayerSurfaceClass.allCases {
                let value = layerPools[key]
                if value == .zero { continue }
                out += empty ? "\n        " : ",\n        "
                out += "\(JSON.quote(key.rawValue)): \(value.json())"
                empty = false
            }
            out += empty ? "}" : "\n      }"
        }
        return out + "\n    }"
    }
}

extension ExportFrame {
    var allocBytesJSON: String { hasAlloc ? String(uiAllocBytes) : "null" }
    var allocCountJSON: String { hasAlloc ? String(uiAllocCount) : "null" }
    var omittedUs: UInt32? { hostValid ? omittedHostUs : nil }
    var runtimeUs: UInt32? { stageValid && hostValid ? runtimeUninstrumentedUs : nil }
    var systemUs: UInt32? { topSystemIdx == 0 ? nil : topSystemUs }

    func rowJSON(seqBase: UInt64, atBase: UInt64, names: [String] = [], includeGpu: Bool = false) -> String {
        var row = "[\(MonitorDelta(seq, minus: seqBase)),\(MonitorDelta(atUs, minus: atBase)),\(outcomeIndex(outcome))"
        row += ",\(JSON.integer(workUs)),\(pacingUs),\(JSON.integer(inputToFrameUs)),\(pollCount),\(flags)"
        row += ",\(allocBytesJSON),\(allocCountJSON),"
        if stageValid {
            row += "["
            var first = true
            for i in 0..<exportStageCount where stageUs(i) > 0 {
                if !first { row += "," }
                first = false
                row += "\(i),\(stageUs(i))"
            }
            row += "]"
        } else { row += "null" }
        if hostValid {
            row += ",["
            for (i, entry) in hostSpans.enumerated() {
                if i != 0 { row += "," }
                row += "\(entry.stageIdx),\(entry.spanId),\(entry.us)"
            }
            row += "]"
        } else { row += ",null" }
        row += ",\(JSON.integer(omittedUs)),\(JSON.integer(runtimeUs)),\(JSON.quote(topSystem(from: names)))"
        row += ",\(JSON.integer(systemUs))"
        if includeGpu {
            row += ",\(JSON.integer(gpuUs)),\(JSON.integer(drawCalls))"
            row += ",\(JSON.integer(renderPasses)),\(JSON.integer(damagePct))"
        }
        return row + "]"
    }
}
