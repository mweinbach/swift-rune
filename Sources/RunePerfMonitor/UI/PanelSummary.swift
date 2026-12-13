import Foundation

public let defaultPanelTitle = "Rune Performance"
public let summarySchemaVersion = "rune.perf.summary.v1"
#if os(Windows)
let panelIsWindows = true
#else
let panelIsWindows = false
#endif

private func panelTitle(_ title: String?) -> String {
    guard let title, !title.isEmpty else { return defaultPanelTitle }
    return title
}

/// Compact text for clipboard sharing. Full traces use `captureExport`.
public func formatSummaryText(_ snapshot: PanelSnapshot, title: String? = nil,
                              attribution: PerfAttribution = .init()) -> String {
    formatSummaryText(snapshot, title: title, attribution: attribution, isWindows: panelIsWindows)
}

func formatSummaryText(_ snapshot: PanelSnapshot, title: String? = nil, attribution: PerfAttribution = .init(),
                       isWindows: Bool) -> String {
    let w = snapshot.window
    let l = w.latency
    let caches = w.caches
    let stage = w.dominantBreachStage.map(stagePrettyLabel) ?? "none"
    var out = """
        \(panelTitle(title)) Snapshot
        verdict: \(l.verdict.rawValue) (\(l.breaches)/\(l.count) >= \(format1(l.budgetMs)) ms, min \(l.minimumSamples))
        capture: \(captureLabel(w.capture)) | activity: \(formatActivity(w.activity))
        p50: \(formatBinRange(l.p50)) | p95: \(formatBinRange(l.p95)) | p99: \(formatBinRange(l.p99)) | p99.5: \(formatBinRange(l.p995))
        mean: \(format2(l.meanMs)) ms | max: \(format2(l.maxMs)) ms | alloc: \(formatAllocMean(w.meanAllocBytes))
        caches: memo \(formatCachePct(caches.memo).0) | paint \(formatCachePct(caches.paint).0) | app \(formatCachePct(caches.app).0)
        dominantBreachStage: \(stage) (eligible \(w.eligibleStageFrames))
        process: \(processText(snapshot.process, isWindows: isWindows))
        """
    if !attribution.spans.isEmpty {
        out += "\nspans:"
        for span in attribution.spans {
            out += " " + (span.stage.map { $0 + "/" } ?? "") + span.name + "=" + formatSpanUs(span.durationUs)
        }
    }
    if !attribution.gauges.isEmpty {
        out += "\ngauges:"
        for gauge in attribution.gauges {
            out += " " + gauge.name + "=" + formatBytesGauge(gauge.bytes)
        }
    }
    return out
}

private func processText(_ process: ProcessMetrics, isWindows: Bool) -> String {
    if process.status == .unsupported { return "unsupported (web)" }
    guard process.status == .available, let latest = process.latest else { return "waiting" }
    let pm = primaryMemory(latest, isWindows: isWindows)
    let heap = latest.heapLiveBytes.flatMap { UInt64(exactly: $0) }
    var value = pm.label.lowercased() + " " + formatBytesMb(pm.bytes)
    if pm.kind == .privateWs {
        value += " | rss " + formatBytesMb(pm.rssBytes)
        if let peak = pm.peakBytes { value += " | rssPeak " + formatBytesMb(peak) }
        if let shared = pm.sharedBytes { value += " | sharedWs ~" + formatBytesMb(shared) }
        if let commit = pm.commitBytes { value += " | commit " + formatBytesMb(commit) }
    } else {
        if let peak = pm.peakBytes { value += " | peak " + formatBytesMb(peak) }
        value += " | " + pm.secondaryLabel.lowercased() + " " + formatBytesMb(pm.secondaryBytes)
        if pm.kind == .rss, let shared = pm.sharedBytes { value += " | shared ~" + formatBytesMb(shared) }
    }
    value += " | heap " + formatBytesMb(heap)
    if let breakdown = memoryBreakdown(pm) {
        let key = pm.kind == .privateWs ? "nonHeapPrivate" : "overhead"
        value += " (\(breakdown.heapPct)%) | \(key) \(formatBytesMb(breakdown.nonHeapBytes)) (\(breakdown.overheadPct)%)"
    } else if isHeapExceedingPrimary(pm) {
        value += " | heapExceedsResident true"
    }
    value += pm.kind == .rss ? " | slope " : " | rssSlope "
    value += process.slopeMbPerSec.map { formatSignedRate($0, twoDecimals: true) } ?? "n/a"
    if let drop = process.restDropMb {
        value += pm.kind == .rss ? " | rest " : " | rssRest "
        value += formatRestDropMb(drop)
    }
    return value
}

private enum SummaryJSON {
    static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "null" }
        return String(format: "%.4f", value)
    }

    static func bin(_ value: BinMetrics?) -> String {
        guard let value, value.lowerMs.isFinite else { return "null" }
        return #"{"lowerMs":\#(number(value.lowerMs)),"upperExclusiveMs":\#(number(value.upperExclusiveMs))}"#
    }

    static func cache(_ counts: CacheCounts) -> String {
        #"{"hits":\#(counts.hits),"misses":\#(counts.misses),"hitRate":\#(number(counts.hitRate))}"#
    }

    static func activity(_ value: Activity) -> String {
        switch value {
        case .unknown: #"{"kind":"unknown"}"#
        case .rest: #"{"kind":"rest"}"#
        case .idle: #"{"kind":"idle"}"#
        case .active(let hz): #"{"kind":"active","drawnHz":\#(number(hz))}"#
        case .phantomWake(let hz): #"{"kind":"phantomWake","unchangedHz":\#(number(hz))}"#
        }
    }

    static func window(_ w: WindowMetrics) -> String {
        let l = w.latency
        let stages = w.meanStages.map {
            "{" + $0.groupMs.map { MonitorJSON.quote($0.key) + ":" + number($0.ms) }.joined(separator: ",") + "}"
        } ?? "null"
        var value = #"{"revision":\#(w.revision),"capture":\#(MonitorJSON.quote(captureLabel(w.capture)))"#
        value += #","activity":\#(activity(w.activity)),"ceilMs":\#(number(w.ceilMs.map { Double($0) }))"#
        value += #","meanAllocBytes":\#(number(w.meanAllocBytes))"#
        value += #","dominantBreachStage":\#(MonitorJSON.quote(w.dominantBreachStage.map(stagePrettyLabel)))"#
        value += #","eligibleStageFrames":\#(w.eligibleStageFrames),"latency":{"verdict":\#(MonitorJSON.quote(l.verdict.rawValue))"#
        value += #","count":\#(l.count),"minimumSamples":\#(l.minimumSamples),"breaches":\#(l.breaches)"#
        value += #","budgetMs":\#(number(l.budgetMs)),"meanMs":\#(number(l.meanMs)),"maxMs":\#(number(l.maxMs))"#
        value += #","p50":\#(bin(l.p50)),"p95":\#(bin(l.p95)),"p99":\#(bin(l.p99)),"p995":\#(bin(l.p995))}"#
        value += #","caches":{"memo":\#(cache(w.caches.memo)),"paint":\#(cache(w.caches.paint)),"app":\#(cache(w.caches.app))}"#
        value += #","meanStagesMs":\#(stages),"frameCount":\#(w.frameCount)}"#
        return value
    }

    static func process(_ p: ProcessMetrics, isWindows: Bool) -> String {
        var value = #"{"status":\#(MonitorJSON.quote(p.status.rawValue)),"revision":\#(p.revision),"sampleCount":\#(p.samples.count)"#
        value += #","rssSlopeBytesPerSec":\#(number(p.rssSlopeBytesPerSec))"#
        value += #","lastRestDropBytes":\#(p.lastRestDropBytes?.description ?? "null"),"latest":"#
        guard let latest = p.latest else { return value + "null}" }
        let pm = primaryMemory(latest, isWindows: isWindows)
        value += #"{"primaryLabel":\#(MonitorJSON.quote(pm.label)),"primaryBytes":\#(MonitorJSON.integer(pm.bytes))"#
        value += #","residentBytes":\#(MonitorJSON.integer(latest.residentBytes))"#
        value += #","anonymousResidentBytes":\#(MonitorJSON.integer(latest.anonymousResidentBytes))"#
        value += #","privateCommitBytes":\#(MonitorJSON.integer(latest.privateCommitBytes))"#
        value += #","footprintBytes":\#(MonitorJSON.integer(latest.footprintBytes))"#
        value += #","heapLiveBytes":\#(MonitorJSON.integer(latest.heapLiveBytes))}}"#
        return value
    }

    static func span(_ p: PerfSpanEntry) -> String {
        let share = number(p.sharePct.map { Double($0) })
        return #"{"name":\#(MonitorJSON.quote(p.name)),"stage":\#(MonitorJSON.quote(p.stage)),"durationUs":\#(p.durationUs),"sharePct":\#(share)}"#
    }

    static func gauge(_ g: PerfByteGauge) -> String {
        #"{"name":\#(MonitorJSON.quote(g.name)),"bytes":\#(g.bytes),"detail":\#(MonitorJSON.quote(g.detail))}"#
    }
}

public func formatSummaryJSON(_ snapshot: PanelSnapshot, title: String? = nil,
                              attribution: PerfAttribution = .init()) -> String {
    formatSummaryJSON(snapshot, title: title, attribution: attribution, isWindows: panelIsWindows)
}

func formatSummaryJSON(_ snapshot: PanelSnapshot, title: String? = nil, attribution: PerfAttribution = .init(),
                       isWindows: Bool) -> String {
    var result = #"{"schema":\#(MonitorJSON.quote(summarySchemaVersion)),"title":\#(MonitorJSON.quote(panelTitle(title)))"#
    result += #","window":\#(SummaryJSON.window(snapshot.window))"#
    result += #","process":\#(SummaryJSON.process(snapshot.process, isWindows: isWindows))"#
    result += #","spans":[\#(attribution.spans.map(SummaryJSON.span).joined(separator: ","))]"#
    result += #","gauges":[\#(attribution.gauges.map(SummaryJSON.gauge).joined(separator: ","))]}"#
    return result
}
