import Rune
import Foundation

private let heapExceedsWorkingSet = "Live heap exceeds resident WS (pages trimmed/paged out)"

struct MemoryFooter: Equatable {
    let leftLabel: String
    let leftValue: String
    let rightLabel: String
    let rightValue: String
}

func buildMemoryFooter(_ primary: PrimaryMemory, restDropMb: Int64?) -> MemoryFooter {
    let left = primary.kind == .privateWs ? ("RSS", formatBytesMb(primary.rssBytes))
                                         : ("Peak", formatBytesMb(primary.peakBytes))
    let right: (String, String)
    if let restDropMb { right = ("Rest", formatRestDropMb(restDropMb)) }
    else if let commit = primary.commitBytes { right = ("Commit", formatBytesMb(commit)) }
    else if let anon = primary.anonBytes { right = ("Anon", formatBytesMb(anon)) }
    else if primary.kind == .footprint, let rss = primary.rssBytes { right = ("RSS", formatBytesMb(rss)) }
    else { right = ("Rest", "—") }
    return MemoryFooter(leftLabel: left.0, leftValue: left.1, rightLabel: right.0, rightValue: right.1)
}

struct GfxGaugeReadout: Equatable {
    let label: String
    let value: String
    let hasValue: Bool
    let tooltip: String
}

let allocationTooltip = "UI frame allocation rate\nMean heap allocated per drawn frame\nAmber above 100 KB/f"

func formatHeapTooltip(_ primary: PrimaryMemory) -> String {
    let title = "Live heap\n"
    if let b = memoryBreakdown(primary) {
        return title + "\(formatBytesMb(b.heapBytes)) (\(b.heapPct)% of \(primary.label))"
    }
    if isHeapExceedingPrimary(primary) { return title + "Exceeds resident WS (pages trimmed/paged out)" }
    return title + (primary.heapBytes == nil ? "Heap measurement unavailable" : "Counted allocations")
}

func formatNativeTooltip(_ primary: PrimaryMemory) -> String {
    let title = switch primary.kind {
    case .privateWs: "Non-heap private memory"
    case .footprint: "Process footprint outside live heap"
    case .rss: "Resident outside live heap"
    }
    let sources = primary.kind == .rss ? "shared, driver, stacks" : "allocator, driver, stacks"
    if let b = memoryBreakdown(primary) {
        return "\(title)\n\(formatBytesMb(b.nonHeapBytes)) (\(b.overheadPct)% — \(sources))"
    }
    return title + (primary.heapBytes == nil ? "\nHeap measurement unavailable" : "\nIncludes " + sources)
}

private func graphicsDetail(_ detail: String) -> String? {
    var result = detail.trimmingCharacters(in: .whitespacesAndNewlines)
    func remove(_ prefix: String) -> Bool {
        guard result.hasPrefix(prefix) else { return false }
        result = String(result.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return true
    }
    if remove("Logical GPU") { _ = remove("textures & buffers") || remove("memory") }
    else if remove("Rune CPU") { _ = remove("glyph & image atlas") || remove("atlas") }
    else { return result.isEmpty ? nil : result }
    result = String(result.drop(while: { $0.isWhitespace || "·-—:/".contains($0) }))
    return result.isEmpty ? nil : result
}

func resolveGfxGauge(_ renderer: RendererKind, gauges: [PerfByteGauge]) -> GfxGaugeReadout {
    // Logical residency is independent of the process RAM series. Prefer the
    // named producer counters over app-supplied labels, preserving extras.
    var logical: PerfByteGauge?, evictable: PerfByteGauge?, atlas: PerfByteGauge?
    var fallbackGPU: PerfByteGauge?, fallbackEvictable: PerfByteGauge?, fallbackAtlas: PerfByteGauge?
    var extras: [PerfByteGauge] = []
    for gauge in gauges {
        let name = gauge.name
        if name == "gpu.logical" {
            if let logical { extras.append(logical) }
            logical = gauge
        } else if name == "gpu.evictable" {
            if let evictable { extras.append(evictable) }
            evictable = gauge
        } else if name == "rune.cpu_atlas" {
            if let atlas { extras.append(atlas) }
            atlas = gauge
        } else if fallbackGPU == nil && name.contains("gpu") && !name.contains("evict") {
            fallbackGPU = gauge
        } else if fallbackEvictable == nil && name.contains("evictable") {
            fallbackEvictable = gauge
        } else if fallbackAtlas == nil && name.contains("cpu_atlas") {
            fallbackAtlas = gauge
        } else {
            extras.append(gauge)
        }
    }
    if logical != nil, let fallbackGPU { extras.append(fallbackGPU) }
    if evictable != nil, let fallbackEvictable { extras.append(fallbackEvictable) }
    if atlas != nil, let fallbackAtlas { extras.append(fallbackAtlas) }
    let gpu = logical ?? fallbackGPU
    let cpu = atlas ?? fallbackAtlas
    let software = renderer.isCpu || ((gpu?.bytes ?? 0) == 0 && cpu != nil)
    let primary = software ? cpu : gpu
    var tip = software ? "Software rasterizer atlas" : "Logical GPU memory"
    if let primary { tip += " · " + formatBytesGauge(primary.bytes) }
    tip += software ? "\nGlyph & image surfaces" : "\nTextures & buffers (separate from OS RAM)"
    let limit = 72
    if let detail = primary?.detail.flatMap(graphicsDetail) {
        tip += "\n" + elideMiddleChars(detail, limit: limit)
    }
    if !software, let evictable = evictable ?? fallbackEvictable {
        tip += "\n\(formatBytesGauge(evictable.bytes)) evictable"
    }
    for gauge in extras {
        let name = gauge.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { continue }
        var line = elideMiddleChars("\(name): \(formatBytesGauge(gauge.bytes))", limit: limit)
        let room = limit - line.unicodeScalars.count - 3
        if room >= 6, let detail = gauge.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
            line += " (" + elideMiddleChars(detail, limit: room) + ")"
        }
        tip += "\n" + line
    }
    return .init(label: software ? "CPU atlas" : "GPU", value: primary.map { formatBytesGauge($0.bytes) } ?? "—",
                 hasValue: primary != nil, tooltip: tip)
}

func formatMemoryTooltip(_ primary: PrimaryMemory, slopeMb: Double?, restDropMb: Int64?) -> String {
    let rss = primary.kind == .rss
    var value = primary.label + " " + formatBytesMb(primary.bytes)
    func segment(_ label: String, _ bytes: UInt64?, sameLine: Bool = false) {
        if let bytes { value += (sameLine ? " · " : "\n") + label + " " + formatBytesMb(bytes) }
    }
    func appendHeap() {
        if let breakdown = memoryBreakdown(primary) {
            let gap = primary.kind == .privateWs ? "Non-heap private" : "Overhead"
            let sources = rss ? "alloc, GPU, stacks, files" : "alloc, GPU, stacks"
            segment("Heap live", breakdown.heapBytes)
            value += " (\(breakdown.heapPct)%)"
            segment(gap, breakdown.nonHeapBytes)
            value += " (\(breakdown.overheadPct)%: \(sources))"
        } else if let heap = primary.heapBytes.flatMap({ UInt64(exactly: $0) }) {
            segment("Heap live", heap)
            if isHeapExceedingPrimary(primary) { value += "\n" + heapExceedsWorkingSet }
        } else {
            value += "\nHeap live unavailable"
        }
    }
    switch primary.kind {
    case .privateWs:
        value += " (Task Manager)"
        appendHeap()
        segment("RSS", primary.rssBytes)
        if primary.rssBytes != nil, let shared = primary.sharedBytes {
            value += " (≈ \(formatBytesMb(shared)) shared WS)"
        }
        segment("RSS peak", primary.peakBytes)
        segment("Commit", primary.commitBytes, sameLine: primary.peakBytes != nil)
    case .footprint:
        segment("Peak", primary.peakBytes, sameLine: true)
        segment("RSS", primary.rssBytes)
        appendHeap()
    case .rss:
        segment("Peak", primary.peakBytes, sameLine: true)
        segment("Commit", primary.commitBytes, sameLine: true)
        segment("Anon RSS", primary.anonBytes)
        segment("Shared", primary.sharedBytes, sameLine: primary.anonBytes != nil)
        appendHeap()
    }
    if let slopeMb, slopeMb.isFinite {
        value += (rss ? "\nSlope " : "\nRSS slope ") + formatSignedRate(slopeMb, twoDecimals: false)
    }
    if let restDropMb, restDropMb != 0 {
        value += (slopeMb?.isFinite == true ? " · " : "\n")
        value += (rss ? "Rest " : "RSS rest ") + formatRestDropMb(restDropMb)
    }
    return value
}
