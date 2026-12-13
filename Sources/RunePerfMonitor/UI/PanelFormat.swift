import Foundation
import enum Rune.FrameStage

/// The view and the memo version share the rounded value. Repeated versions
/// of the same visible text avoid allocating a formatted string each frame.
private enum DisplayNumber: Hashable {
    enum Unit: String { case plain = "", percent = "%", bytes = " B", kb = " KB", mb = " MB", gb = " GB", kbf = " KB/f", mbf = " MB/f" }
    case unavailable
    case fixed(Int64, digits: Int, unit: Unit)
    case large(Double, digits: Int, unit: Unit)

    static func rounded(_ value: Double?, digits: Int, unit: Unit = .plain) -> Self {
        guard let value, value.isFinite else { return .unavailable }
        let magnitude = abs(value)
        guard magnitude < 1e15 else { return .large(value, digits: digits, unit: unit) }
        guard magnitude >= 0.001 else { return .fixed(0, digits: digits, unit: unit) }
        // Multiply the significand before shifting to preserve ties-to-even
        // for values such as 2.675, just below the decimal rounding boundary.
        let factor: UInt64 = digits == 2 ? 100 : digits == 1 ? 10 : 1
        let scaled = (value.significandBitPattern | (1 << 52)) * factor
        let shift = 52 - magnitude.exponent
        let half = UInt64(1) << (shift - 1)
        let ticks = scaled >> shift
        let remainder = scaled & (2 * half - 1)
        let roundUp = remainder > half || (remainder == half && ticks & 1 == 1)
        let result = Int64(ticks + (roundUp ? 1 : 0))
        return .fixed(value < 0 ? -result : result, digits: digits, unit: unit)
    }

    var text: String {
        switch self {
        case .unavailable: return "—"
        case .large(let value, let digits, let unit):
            return String(format: "%.*f", digits, value) + unit.rawValue
        case .fixed(let n, let digits, let unit):
            if digits == 0 { return String(n) + unit.rawValue }
            let factor: UInt64 = digits == 2 ? 100 : 10
            let fraction = n.magnitude % factor
            var result = n < 0 ? "-" : ""
            result += String(n.magnitude / factor)
            result += digits == 2 && fraction < 10 ? ".0" : "."
            result += String(fraction)
            return result + unit.rawValue
        }
    }

    var key: UInt64 { UInt64(truncatingIfNeeded: hashValue) }
}

func format1Key(_ value: Double?) -> UInt64 { DisplayNumber.rounded(value, digits: 1).key }
func format2Key(_ value: Double?) -> UInt64 { DisplayNumber.rounded(value, digits: 2).key }
public func format1(_ value: Double?) -> String { DisplayNumber.rounded(value, digits: 1).text }
public func format2(_ value: Double?) -> String { DisplayNumber.rounded(value, digits: 2).text }

private func allocationMean(_ meanBytes: Double?) -> DisplayNumber {
    guard let meanBytes, meanBytes.isFinite, meanBytes >= 0 else { return .unavailable }
    let kb = meanBytes / 1_024
    return kb >= 1_024 ? .rounded(kb / 1_024, digits: 1, unit: .mbf) : .fixed(Int64(kb.rounded()), digits: 0, unit: .kbf)
}

func formatAllocMeanKey(_ meanBytes: Double?) -> UInt64 { allocationMean(meanBytes).key }
public func formatAllocMean(_ meanBytes: Double?) -> String { allocationMean(meanBytes).text }

private func cachePct(_ counts: CacheCounts) -> (DisplayNumber, Bool) {
    guard let rate = counts.hitRate, rate.isFinite else { return (.unavailable, false) }
    let pct = min(100, max(0, rate * 100))
    return (.rounded(pct, digits: 1, unit: .percent), counts.total >= 50 && pct < 85)
}

func formatCachePctKey(_ counts: CacheCounts) -> (UInt64, Bool) {
    let (number, cold) = cachePct(counts)
    return (number.key, cold)
}

public func formatCachePct(_ counts: CacheCounts) -> (String, Bool) {
    let (number, cold) = cachePct(counts)
    return (number.text, cold)
}

public func formatSignedRate(_ mbPerSec: Double?, twoDecimals: Bool) -> String {
    guard let rate = mbPerSec, rate.isFinite else { return "—" }
    let number = DisplayNumber.rounded(rate, digits: twoDecimals ? 2 : 1)
    if case .fixed(0, _, _) = number { return number.text + " MB/s" }
    return (rate > 0 ? "+" : "") + number.text + " MB/s"
}

public func formatBinShort(_ bin: BinMetrics?, budgetMs: Double) -> String {
    guard let bin, bin.lowerMs.isFinite else { return "—" }
    let v = bin.lowerMs <= 0 && bin.lowerMs > -0.005 ? 0 : bin.lowerMs
    if bin.upperExclusiveMs == nil {
        let rounded = v.rounded()
        let bound: Int64 = rounded >= Double(Int64.max) ? .max :
            rounded <= Double(Int64.min) ? .min : Int64(rounded)
        return "≥\(bound)"
    }
    let budget = budgetMs.isFinite && budgetMs > 0 ? budgetMs : Double(defaultBudgetMs)
    if v < budget && (v * 10).rounded() / 10 >= budget {
        return format2((v * 100).rounded() / 100 >= budget ? (v * 100).rounded(.down) / 100 : v)
    }
    return format1(v)
}

public func formatRestDropMb(_ dropMb: Int64) -> String {
    (dropMb > 0 ? "-" : dropMb < 0 ? "+" : "") + "\(dropMb.magnitude) MB"
}

public func formatBinRange(_ bin: BinMetrics?) -> String {
    guard let bin, bin.lowerMs.isFinite else { return "none" }
    let lower = String(format: "%.2f", bin.lowerMs)
    guard let upper = bin.upperExclusiveMs, upper.isFinite else { return ">=\(lower) ms" }
    return "[\(lower), " + String(format: "%.2f", upper) + ") ms"
}

private func bytesMb(_ bytes: UInt64?) -> DisplayNumber {
    guard let bytes else { return .unavailable }
    let mb = Double(bytes) / 1_048_576
    return mb >= 1_024 ? .rounded(mb / 1_024, digits: 2, unit: .gb) : .fixed(Int64(mb.rounded()), digits: 0, unit: .mb)
}

func formatBytesMbKey(_ bytes: UInt64?) -> UInt64 { bytesMb(bytes).key }

public func formatBytesMb(_ bytes: UInt64?, compact: Bool = false) -> String {
    guard compact, let bytes else { return bytesMb(bytes).text }
    let mb = Double(bytes) / 1_048_576
    return mb >= 1_024 ? format1(mb / 1_024) + "G" : "\(UInt64(mb.rounded()))M"
}

private func gaugeNumber(_ bytes: UInt64) -> DisplayNumber {
    let b = Double(bytes)
    if b >= 1_073_741_824 { return .rounded(b / 1_073_741_824, digits: 2, unit: .gb) }
    if b >= 1_048_576 { return .rounded(b / 1_048_576, digits: 1, unit: .mb) }
    if b >= 1_024 { return .fixed(Int64((b / 1_024).rounded()), digits: 0, unit: .kb) }
    return .fixed(Int64(bytes), digits: 0, unit: .bytes)
}

func formatBytesGaugeKey(_ bytes: UInt64) -> UInt64 {
    bytes == 0 ? 0 : max(1, gaugeNumber(bytes).key)
}

public func formatBytesGauge(_ bytes: UInt64) -> String { gaugeNumber(bytes).text }

public func captureLabel(_ capture: Capture) -> String {
    switch capture {
    case .live: "live"
    case .armedTrigger: "armed"
    case .frozen: "frozen"
    }
}

func wholeHz(_ hz: Double) -> UInt64 {
    guard hz.isFinite && hz >= 0 else { return 0 }
    return hz.rounded() >= Double(UInt64.max) ? .max : UInt64(hz.rounded())
}

public func formatActivity(_ activity: Activity, compact: Bool = false) -> String {
    switch activity {
    case .rest: "Rest"
    case .idle: "Idle"
    case .active(let hz): compact ? "\(wholeHz(hz))Hz" : "\(wholeHz(hz)) Hz"
    case .phantomWake(let hz): compact ? "!\(wholeHz(hz))Hz" : "Wake \(wholeHz(hz)) Hz"
    case .unknown: compact ? "…" : "Warming"
    }
}

public func stagePrettyLabel(_ stage: FrameStage) -> String {
    switch stage {
    case .systemFontFallback: "Font fallback"
    case .input: "Input"
    case .motion: "Motion"
    case .a11y: "A11y"
    case .glyphAtlas: "Glyph atlas"
    case .textWarm: "Text warm"
    case .text: "Text"
    case .layout: "Layout"
    case .apply: "Apply"
    case .paint: "Paint"
    case .view: "View"
    case .commit: "Commit"
    case .encode: "Encode"
    case .submit: "Submit"
    case .upload: "Upload"
    case .runtime: "Runtime"
    case .redraw: "Redraw"
    case .displayLink: "Display link"
    case .acquire: "Acquire"
    case .present: "Present"
    @unknown default: "Other"
    }
}

public func stageToGroupKey(_ stage: FrameStage) -> String { defaultStageGroup(stage).rawValue }

public func groupLabel(_ key: String) -> String {
    switch key {
    case "host": "Runtime"
    case "text": "Text"
    case "layout": "Layout"
    case "paint": "Paint"
    case "view": "View"
    case "encodeSubmit": "Encode"
    case "pacing": "Pacing"
    case "unattributed": "Unattributed"
    default: "Other"
    }
}

public func formatSpanUs(_ us: UInt64) -> String {
    let ms = Double(us) / 1_000
    return (ms >= 10 ? format1(ms) : format2(ms)) + " ms"
}
