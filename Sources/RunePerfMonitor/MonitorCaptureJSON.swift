import Foundation
import Rune

private typealias JSON = MonitorJSON

extension CaptureExport {
    public func toJSONString() -> String {
        var result = ""
        result.reserveCapacity(4_096 + frameCount * 96)
        writeJSON { result += $0 }
        return result
    }

    #if !os(WASI)
    /// Stream the capture to an open destination, propagating short writes
    /// and output errors. The caller owns the lifetime of the stream.
    public func writeJSON(to output: OutputStream) throws {
        try writeJSON { fragment in
            var value = fragment
            try value.withUTF8 { bytes in try Self.write(bytes, to: output) }
        }
    }

    private static func write(_ bytes: UnsafeBufferPointer<UInt8>, to output: OutputStream) throws {
        guard let first = bytes.baseAddress else { return }
        var index = 0
        while index < bytes.count {
            let count = output.write(first + index, maxLength: bytes.count - index)
            guard count > 0 else { throw output.streamError ?? CocoaError(.fileWriteUnknown) }
            index += count
        }
    }
    #endif

    /// Emit a complete capture in order, keeping the frame and memory
    /// tables row-oriented even for a long incident.
    public func writeJSON(_ write: (String) throws -> Void) rethrows {
        try write("{\n  \"schema\": \(JSON.quote(schema)),\n  \"exportedAt\": \(JSON.utc(meta.exportedAtMs)),")
        try write("\n  \"meta\": \(metaJSON),\n  \"dictionaries\": \(dictionariesJSON),")
        try write("\n  \"summary\": \(summaryJSON)")
        if let fastPaths { try write(",\n  \"fastPaths\": \(fastPaths.captureJSON)") }
        try write(",\n  \"spikes\": [")
        for (index, spike) in spikes.enumerated() {
            try write((index == 0 ? "\n    " : ",\n    ") + spikeJSON(spike))
        }
        if !spikes.isEmpty { try write("\n  ") }
        try write("],\n  \"memory\": \(memoryPrefix)")
        for (index, row) in memoryRows.enumerated() {
            try write((index == 0 ? "\n      " : ",\n      ") + row.captureJSON)
        }
        if !memoryRows.isEmpty { try write("\n    ") }
        let seqBase = frames.first?.seq ?? 0
        let atBase = frames.first?.atUs ?? 0
        try write("]\n  },\n  \"frames\": {\n    \"seqBase\": \(seqBase),\n    \"atBaseUs\": \(atBase),")
        let includeGpu = frames.contains { $0.hasGpuStats || $0.gpuUs != nil }
        let gpuColumns = includeGpu ? #","gpuUs","drawCalls","renderPasses","damagePct""# : ""
        try write("\n    " + #""cols": ["dSeq","dAtUs","outcome","workUs","pacingUs","inToFrUs","pollN","flags","allocB","allocN","stages","hostSpans","omittedHostUs","rtUninstrUs","topSys","topSysUs"\#(gpuColumns)],"#)
        try write("\n    \"rows\": [")
        for (index, frame) in frames.enumerated() {
            try write((index == 0 ? "\n      " : ",\n      ") + frame.rowJSON(
                seqBase: seqBase, atBase: atBase, names: topSystemNames, includeGpu: includeGpu))
        }
        if !frames.isEmpty { try write("\n    ") }
        try write("]\n  }\n}\n")
    }

    private var metaJSON: String {
        let m = meta
        let fields = [
            ("app", m.app), ("appVersion", m.appVersion), ("channel", m.channel),
            ("os", m.os), ("arch", m.arch), ("routeKind", m.routeKind),
            ("windowKind", m.windowKind), ("theme", m.theme),
        ]
        var out = "{ " + fields.map { "\"\($0.0)\": \(JSON.quote($0.1))" }.joined(separator: ", ")
        out += #", "displayHz": \#(JSON.number(m.displayHz)), "scaleFactor": \#(JSON.number(m.scaleFactor))"#
        out += #", "viewport": [\#(m.viewport.x), \#(m.viewport.y)], "windowCount": \#(m.windowCount)"#
        out += #", "tabCount": \#(m.tabCount), "runningPluginCount": \#(m.runningPluginCount), "serverCount": \#(m.serverCount)"#
        if let gpu = gpuMeta {
            out += #", "gpu": { "adapterName": \#(JSON.quote(gpu.adapterName))"#
            out += #", "vendorId": \#(gpu.vendorId), "deviceId": \#(gpu.deviceId)"#
            out += #", "backend": \#(JSON.quote(gpu.backend)), "driver": \#(JSON.quote(gpu.driver))"#
            out += #", "driverInfo": \#(JSON.quote(gpu.driverInfo)), "surfaceFormat": \#(JSON.quote(gpu.surfaceFormat))"#
            out += #", "presentMode": \#(JSON.quote(gpu.presentMode)), "frameLatency": \#(gpu.frameLatency)"#
            out += #", "forcesWholeFrames": \#(gpu.forcesWholeFrames) }"#
        }
        return out + " }"
    }

    private var dictionariesJSON: String {
        #"""
        {
            "stages": \#(JSON.strings(stageNames)),
            "hostSpans": \#(JSON.strings(hostSpanTable.names)),
            "outcomes": ["drawn", "unchanged", "skipped"]
          }
        """#
    }

    private var verdictJSON: String {
        switch verdict {
        case .calm: #"{ "kind": "calm" }"#
        case .breach: #"{ "kind": "breach" }"#
        case .warming(let count, let target): #"{ "kind": "warming", "count": \#(count), "target": \#(target) }"#
        }
    }

    private var activityJSON: String {
        switch activity {
        case .unknown: #"{ "kind": "unknown" }"#
        case .idle: #"{ "kind": "idle" }"#
        case .rest: #"{ "kind": "rest" }"#
        case .active(let hz): #"{ "kind": "active", "drawnHz": \#(JSON.number(hz)) }"#
        case .phantomWake(let hz): #"{ "kind": "phantomWake", "unchangedHz": \#(JSON.number(hz)) }"#
        }
    }

    private func stage(_ id: UInt8) -> String {
        Int(id) < stageNames.count ? stageNames[Int(id)] : "other"
    }

    private func span(_ id: UInt8) -> String { hostSpanTable.nameByIndex(Int(id)) ?? "unknown" }

    private var summaryJSON: String {
        let mode = switch captureMode {
        case .live: "live"
        case .armedTrigger: "armedTrigger"
        case .frozen: "frozen"
        }
        let outcomes = ring.outcomeCounts
        var out = #"""
        {
            "verdict": \#(verdictJSON),
            "captureMode": "\#(mode)",
            "activity": \#(activityJSON),
            "budgetMs": \#(JSON.ms(budgetUs)),
            "rollingWindow": \#(rolling.captureJSON),
            "caches": { "memo": \#(JSON.cache(memoCache)), "paint": \#(JSON.cache(paintCache)), "app": \#(JSON.cache(appCache)) },
            "ring": { "retained": \#(ring.retained), "capacity": \#(ring.capacity), "spanMs": \#(JSON.ms(ring.spanUs)), "outcomeCounts": { "drawn": \#(outcomes[0]), "unchanged": \#(outcomes[1]), "skipped": \#(outcomes[2]) }, "omittedQuietAttempts": \#(ring.omittedQuietAttempts), "hostUnavailableCount": \#(ring.hostUnavailableCount) },
            "topHostSpans": [
        """#
        for (i, host) in topHostSpans.enumerated() {
            out += i == 0 ? "\n      " : ",\n      "
            out += #"{ "stage": \#(JSON.quote(stage(host.stageIdx))), "span": \#(JSON.quote(span(host.spanId)))"#
            out += #", "totalMs": \#(JSON.ms(host.totalUs)), "maxMs": \#(JSON.ms(host.maxUs))"#
            out += #", "breachTotalMs": \#(JSON.ms(host.breachTotalUs)), "count": \#(host.count) }"#
        }
        if !topHostSpans.isEmpty { out += "\n    " }
        out += "],\n    \"topSystems\": ["
        for (i, system) in topSystems.enumerated() {
            out += i == 0 ? "\n      " : ",\n      "
            out += #"{ "name": \#(JSON.quote(system.name)), "totalMs": \#(JSON.ms(system.totalUs))"#
            out += #", "maxMs": \#(JSON.ms(system.maxUs)), "count": \#(system.count) }"#
        }
        if !topSystems.isEmpty { out += "\n    " }
        out += "]"
        if let gpu = gpuSummary {
            out += ",\n    " + #""gpu": { "samples": \#(gpu.samples), "meanMs": \#(JSON.ms(gpu.meanUs))"#
            out += #", "p50Ms": \#(JSON.ms(gpu.p50Us)), "p95Ms": \#(JSON.ms(gpu.p95Us))"#
            out += #", "maxMs": \#(JSON.ms(gpu.maxUs)) }"#
        }
        return out + "\n  }"
    }

    private func spikeJSON(_ f: ExportFrame) -> String {
        var out = #"{ "seq": \#(f.seq), "atMs": \#(JSON.ms(f.atUs)), "workMs": \#(JSON.ms(f.workUs))"#
        out += #", "pacingMs": \#(JSON.ms(f.pacingUs)), "inputToFrameMs": \#(JSON.ms(f.inputToFrameUs))"#
        out += #", "pollCount": \#(f.pollCount), "allocBytes": \#(f.allocBytesJSON), "allocCount": \#(f.allocCountJSON)"#
        out += ", \"stagesMs\": "
        if f.stageValid {
            var items = [String]()
            for i in 0..<exportStageCount where f.stageUs(i) != 0 {
                items.append("\(JSON.quote(stageNames[i])): \(JSON.ms(f.stageUs(i)))")
            }
            out += items.isEmpty ? "{}" : "{ " + items.joined(separator: ", ") + " }"
        } else { out += "null" }
        out += ", \"hostSpansMs\": "
        if f.hostValid {
            let items = f.hostSpans.map { entry -> String in
                let key = stage(entry.stageIdx) + "/" + span(entry.spanId)
                return "\(JSON.quote(key)): \(JSON.ms(entry.us))"
            }
            out += items.isEmpty ? "{}" : "{ " + items.joined(separator: ", ") + " }"
        } else { out += "null" }
        out += #", "omittedHostMs": \#(JSON.ms(f.omittedUs)), "uninstrumentedRuntimeMs": \#(JSON.ms(f.runtimeUs))"#
        out += #", "topSystem": \#(JSON.quote(f.topSystem(from: topSystemNames))), "topSystemMs": \#(JSON.ms(f.systemUs))"#
        if f.hasGpuStats || f.gpuUs != nil {
            out += #", "gpuMs": \#(JSON.ms(f.gpuUs)), "drawCalls": \#(JSON.integer(f.drawCalls))"#
            out += #", "renderPasses": \#(JSON.integer(f.renderPasses)), "damagePct": \#(JSON.integer(f.damagePct))"#
        }
        return out + " }"
    }

    private var memoryPrefix: String {
        var out = #"""
        {
            "status": \#(JSON.quote(processStatus)),
            "primary": \#(JSON.quote(memoryPrimary)),
            "slopeRssBytesPerSec": \#(JSON.number(slopeRssBytesPerSec)),
            "lastRestReclaim":
        """# + " "
        if let rest = lastRestReclaim {
            out += #"{ "atMs": \#(JSON.ms(rest.atUsSigned)), "deltaBytes": \#(rest.deltaBytes) }"#
        } else { out += "null" }
        if !memoryBreakdown.isEmpty {
            out += ",\n    \"breakdown\": { "
            out += memoryBreakdown.map { "\(JSON.quote($0.name)): \($0.bytes)" }.joined(separator: ", ")
            out += " }"
        }
        if let residency { out += ",\n    \"residency\": " + residency.captureJSON(layerPools: layerPools) }
        out += ",\n    " + #""cols": ["atMs","rss","footprint","commit","heapLive","rssPeak","footprintPeak","anonRss"],"#
        return out + "\n    \"rows\": ["
    }
}
