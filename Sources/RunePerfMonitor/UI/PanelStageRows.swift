import Foundation
import Rune

/// Retain stable ordering for ties without sorting or copying the full host table.
func rankedSpans(_ values: [PerfSpanEntry], limit: Int) -> [PerfSpanEntry] {
    guard limit > 0 else { return [] }
    var output: [PerfSpanEntry] = []
    output.reserveCapacity(min(values.count, limit))
    for entry in values where entry.name.contains(where: { !$0.isWhitespace }) {
        let index = output.firstIndex { $0.durationUs < entry.durationUs } ?? output.count
        if index < limit {
            if output.count == limit { output.removeLast() }
            output.insert(entry, at: index)
        }
    }
    return output
}

func formatCacheWhole(_ counts: CacheCounts) -> (String, Bool) {
    let key = PanelCacheKey(counts)
    return (key.whole.map { "\($0)%" } ?? "—", key.cold)
}

func formatCacheTooltip(_ name: String, counts: CacheCounts) -> String {
    guard counts.hitRate?.isFinite == true else { return "\(name)\nNo samples yet" }
    let (rate, cold) = formatCachePct(counts)
    return "\(name)\n\(rate) hit rate" + (cold ? " (cold < 85%)" : "")
}

func topSystemLine(_ name: String, ms: Double) -> String? {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return nil }
    let prefix = "Top system: ", suffix = " (\(format2(ms)) ms)"
    return prefix + elideMiddleChars(clean, limit: max(8, 72 - prefix.count - suffix.count)) + suffix
}

func formatHostSpansTooltip(_ spans: [PerfSpanEntry], topSystem: (name: String, us: UInt32)?) -> String {
    var value = "Top host spans"
    for entry in rankedSpans(spans, limit: 5) {
        let stage = entry.stage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = stage.isEmpty ? name : stage + "/" + name
        var suffix = " — \(format2(entry.durationMs)) ms"
        if let pct = entry.sharePct, pct.isFinite {
            suffix += " (\(Int(min(100, max(0, pct.rounded()))))%)"
        }
        value += "\n" + elideMiddleChars(label, limit: max(8, 72 - suffix.unicodeScalars.count)) + suffix
    }
    if let (name, us) = topSystem, let line = topSystemLine(name, ms: Double(us) / 1_000) {
        value += "\n" + line
    }
    return value
}

func formatTopSpanLabel(_ name: String, index: Int, topSystem: (name: String, us: UInt32)?) -> String {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard index == 0, let system = topSystem?.name.trimmingCharacters(in: .whitespacesAndNewlines),
          !system.isEmpty, !clean.contains(system) else { return clean }
    return clean + " › " + system
}

extension PanelView {
    func truncateLTR(_ string: String, _ style: TextStyle, _ color: Color) -> Element {
        text(string).font(style).color(color).nowrap().truncate().shrink().minW(0).dir(.ltr)
    }

    func waterfallRow(_ prefix: String, data: WaterfallData, index: Int, active: Bool) -> Element {
        let extra = index == waterfallStageLabels.count
        let ms = extra ? data.unattrMs : data.stages[index]
        let hot = data.culpritMask[index]
        let percent = data.totalMs > 0 ? Int(min(100, max(0, (ms / data.totalMs * 100).rounded()))) : 0
        let title = extra ? "Unattributed" : waterfallStageLabels[index]
        var help = "\(title) · \(format2(ms)) ms (\(percent)% of frame)\n"
        if extra { help += "Work outside timed stage boundaries" }
        else if hot { help += "Budget culprit (target ≤ \(format1(data.budgetMs)) ms)" }
        else if data.hasCulprits { help += "Within remaining stage budget" }
        else { help += "Within \(format1(data.budgetMs)) ms vsync budget" }
        let font = hot ? PanelType.rowLabelNarrowMed : PanelType.rowLabelNarrow
        let label = hot ? theme.textChrome : active ? theme.textMuted : theme.textFaint
        let amount = hot ? theme.vermilion : extra ? theme.textMuted : active ? theme.textChrome : theme.textFaint
        let key = prefix + "-wf-" + (extra ? "unattr" : String(index))
        let track: Element = observer.stageShapes(layout).track(index, fill: theme.surface1)
        return row().key(key).wFull().h(10).gap(6).itemsCenter().shrink(0)
            .help(help).helpDelay(0).helpSide(.top)
            .child(row().w(48).shrink(0).itemsCenter().child(ltr(extra ? "Unattr" : title, font, label)))
            .child(track)
            .child(rightCell(38, ltr(format2(ms), PanelType.rowValueNarrow, amount)))
    }

    func hostSpanRow(_ key: String, name: String, ms: Double?, hot: Bool, bold: Bool, help: String) -> Element {
        let font = bold ? PanelType.rowLabelNarrowMed : PanelType.rowLabelNarrow
        let left = row().grow().shrink().minW(0).gap(3).itemsCenter()
            .child(ltr("↳", PanelType.rowLabelNarrow, hot ? theme.vermilion : theme.textFaint).shrink(0))
            .child(truncateLTR(name, font, hot ? theme.textChrome : theme.textFaint).grow())
        var result = row().key(key).wFull().h(11.5).gap(6).itemsCenter().shrink(0)
            .help(help).helpDelay(0).helpSide(.top).child(left)
        if let ms {
            let value = ltr(format2(ms), PanelType.rowValueNarrow, hot ? theme.vermilion : theme.textMuted)
            result = result.child(rightCell(38, value))
        }
        return result
    }
}
