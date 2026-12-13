import Rune
import Foundation

/// Bound long labels while retaining the prefix and the leaf of a diagnostic path.
func elideMiddleChars(_ text: String, limit: Int) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let chars = trimmed.unicodeScalars
    guard chars.count > limit else { return trimmed }
    guard limit > 1 else { return "…" }
    let keep = limit - 1
    return String(chars.prefix((keep + 1) / 2)) + "…" + String(chars.suffix(keep / 2))
}

extension PanelView {
    func sectionHeader(_ key: String, left: Element, controls: Element?, reserve: Float) -> Element {
        var header = row().key(key).wFull().h(25).px(12).itemsCenter().justifyBetween()
            .gap(6).shrink(0).child(left)
        if controls != nil || reserve > 0 {
            var right = row().gap(4).itemsCenter().shrink(0)
            if let controls { right = right.child(controls) }
            if reserve > 0 { right = right.child(el().size(reserve, 1).shrink(0)) }
            header = header.child(right)
        }
        return header
    }

    func headerLeft(_ key: String, title: String?, readout: Element?) -> Element {
        var left = row().key(key).gap(6).itemsBaseline().shrink().minW(0).clipSoft(0)
        if let title { left = left.child(ltr(title, PanelType.headerLabel, theme.textMuted).shrink(0)) }
        if let readout { left = left.child(readout) }
        return left
    }

    func metricPair(_ key: String, _ label: String, _ value: String, _ ink: Color) -> Element {
        row().key(key).gap(4).itemsBaseline().shrink(0)
            .child(ltr(label, PanelType.meta, theme.textFaint))
            .child(ltr(value, PanelType.metaMed, ink))
    }

    func quantilesTooltip(_ p50: String, _ p95: String, _ p99: String, _ p995: String,
                          maxMs: Double?, input: Double?) -> String {
        let inputLabel = input.map { "\(format1($0)) ms" } ?? "—"
        return "Frame work & input latency\np50 \(p50) ms · p95 \(p95) ms" +
            "\np99 \(p99) ms · p99.5 \(p995) ms\nMax \(format1(maxMs)) ms · Input \(inputLabel)"
    }
}
