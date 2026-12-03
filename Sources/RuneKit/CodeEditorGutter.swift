import Foundation
import Rune

// Line-number gutter layout, soft-wrap row alignment, and active-line band geometry
// (`crates/rune-kit/src/code_editor/gutter.rs`, upstream `9c9667f5c`).

extension CodeEditorGutter {
    /// Horizontal padding inside the line-number gutter (left and right of the digits).
    static let padX: Float = 10.0
    /// Maximum cached wrap-width entries per thread.
    static let maxWrapWidths: Int = 64
    /// Byte budget for cached soft-wrap visual row counts.
    static let wrapRowsBudget: Int = 512 * 1024
}

/// Geometry shared between the line-number gutter and the active-line band behind the editor
/// (`gutter.rs::GutterPlan`).
internal struct CodeEditorGutterPlan: Sendable, Equatable {
    var gutterWidth: Float
    var gutterText: String
    var activeNumRange: Range<Int>
    var activeY: Float
    var activeH: Float

    /// Computes gutter text, digit width, soft-wrap continuation lines, and active-line bounds.
    static func build(
        _ displayText: String,
        _ style: TextStyle,
        _ rawActiveLine: Int,
        _ wrapWidth: Float?
    ) -> CodeEditorGutterPlan {
        let lineCount = displayText.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) } + 1
        let activeLine = min(rawActiveLine, lineCount - 1)
        let linePx = style.resolvedLineHeight

        let digits = max(CodeEditorGutter.digitCount(lineCount), 2)
        let probe = String(repeating: "8", count: digits)
        let digitsW = TextMeasure.measure(probe, style: style).x
        let gutterWidth = (digitsW + 2.0 * CodeEditorGutter.padX).rounded(.up)

        let visualRows: [Int]? = wrapWidth
            .flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
            .map { CodeEditorGutter.visualRowsPerLogicalLine(displayText, lineCount, style, $0) }

        var gutterText = ""
        gutterText.reserveCapacity(lineCount * (digits + 1))
        var activeNumRange = 0..<0
        var visualRow = 0
        var activeY: Float = 0
        var activeH = linePx

        for i in 0..<lineCount {
            let rows = visualRows.map { i < $0.count ? $0[i] : 1 } ?? 1
            if i == activeLine {
                activeY = Float(visualRow) * linePx
                activeH = Float(rows) * linePx
            }
            let numStart = gutterText.utf8.count
            gutterText.append(String(i + 1))
            let numEnd = gutterText.utf8.count
            if i == activeLine {
                activeNumRange = numStart..<numEnd
            }
            if rows > 1 {
                for _ in 1..<rows {
                    gutterText.append("\n")
                }
            }
            if i + 1 < lineCount {
                gutterText.append("\n")
            }
            visualRow += rows
        }

        return CodeEditorGutterPlan(
            gutterWidth: gutterWidth,
            gutterText: gutterText,
            activeNumRange: activeNumRange,
            activeY: activeY,
            activeH: activeH
        )
    }
}

internal enum CodeEditorGutter {
    // MARK: Wrap-width cache (`WRAP_WIDTHS`)

    private struct WrapKey: Hashable, Sendable {
        var runtimeId: UInt64
        var site: String
    }

    private final class WrapWidths: @unchecked Sendable {
        let lock = NSLock()
        var map: [WrapKey: Float] = [:]
    }

    private struct RowsKey: Hashable, Sendable {
        var style: TextStyle
        var widthQ: UInt32
        var src: String
    }

    private final class RestFlag: @unchecked Sendable {
        var registered = false
    }

    private static func ensureRestHook() {
        let flag = runeExecutionLocal(forKey: "rune.kit.codeEditor.gutterRestRegistered", create: RestFlag.init)
        if !flag.registered {
            flag.registered = true
            RuntimeRestHooks.register {
                CodeEditorGutter.restGutterCaches()
            }
        }
    }

    private static var wrapWidths: WrapWidths {
        ensureRestHook()
        return runeExecutionLocal(forKey: "rune.kit.codeEditor.wrapWidths", create: WrapWidths.init)
    }

    private static var wrapRows: BudgetCache<RowsKey, [Int]> {
        ensureRestHook()
        return runeExecutionLocal(forKey: "rune.kit.codeEditor.wrapRows", create: {
            BudgetCache<RowsKey, [Int]>(limitBytes: wrapRowsBudget)
        })
    }

    static func restGutterCaches() {
        let w = runeExecutionLocal(forKey: "rune.kit.codeEditor.wrapWidths", create: WrapWidths.init)
        w.lock.lock()
        w.map.removeAll(keepingCapacity: false)
        w.lock.unlock()
        runeExecutionLocal(forKey: "rune.kit.codeEditor.wrapRows", create: {
            BudgetCache<RowsKey, [Int]>(limitBytes: wrapRowsBudget)
        }).rest()
    }

    static func cachedWrapWidth(_ runtimeId: UInt64, _ site: String) -> Float? {
        let w = wrapWidths
        w.lock.lock()
        defer { w.lock.unlock() }
        return w.map[WrapKey(runtimeId: runtimeId, site: site)]
    }

    /// Records the measured wrap width; returns `true` when it changed by more than half a point.
    static func updateWrapWidth(_ runtimeId: UInt64, _ site: String, _ width: Float) -> Bool {
        if !width.isFinite || width <= 0 {
            return false
        }
        let key = WrapKey(runtimeId: runtimeId, site: site)
        let w = wrapWidths
        w.lock.lock()
        defer { w.lock.unlock() }
        if let prev = w.map[key], abs(prev - width) <= 0.5 {
            return false
        }
        if w.map.count >= maxWrapWidths && w.map[key] == nil {
            w.map.removeAll()
        }
        w.map[key] = width
        return true
    }

    /// Counts visual lines per logical line at `wrapWidth` points, cached by content, style, and
    /// quantized width (`gutter.rs::visual_rows_per_logical_line`, via `TextMeasure.measureLines`).
    static func visualRowsPerLogicalLine(
        _ displayText: String,
        _ lineCount: Int,
        _ style: TextStyle,
        _ wrapWidth: Float
    ) -> [Int] {
        if displayText.isEmpty {
            return [1]
        }
        let widthQ = UInt32(max(0, (wrapWidth * 2.0).rounded()))
        let key = RowsKey(style: style, widthQ: widthQ, src: displayText)
        let cache = wrapRows
        if let hit = cache.get(key) {
            return hit
        }

        let lines = TextMeasure.measureLines(displayText, style: style, maxWidth: wrapWidth)
        var counts = [Int](repeating: 0, count: lineCount)
        if !lines.isEmpty {
            let bytes = Array(displayText.utf8)
            // Walk forward once in O(len) instead of rescanning from byte 0 per visual line.
            var cursor = 0
            var logical = 0
            for (range, _) in lines {
                let start = min(range.lowerBound, bytes.count)
                while cursor < start {
                    if bytes[cursor] == UInt8(ascii: "\n") {
                        logical += 1
                    }
                    cursor += 1
                }
                if logical < counts.count {
                    counts[logical] += 1
                }
            }
        }
        for i in counts.indices where counts[i] == 0 {
            counts[i] = 1
        }
        let costBytes = displayText.utf8.count + counts.count * MemoryLayout<Int>.stride + 64
        cache.insert(key, value: counts, bytes: costBytes)
        return counts
    }

    static func digitCount(_ n: Int) -> Int {
        n < 10 ? 1 : String(n).count
    }

    /// Builds the non-interactive line-number gutter column aligned row-for-row with the code pane.
    static func buildGutter<State>(
        _ k: Kit,
        _ plan: CodeEditorGutterPlan,
        _ style: TextStyle,
        _ padY: Float,
        _ minInnerH: Float,
        _ activeBg: Color?
    ) -> El<State> {
        var numbers: El<State> = text(plan.gutterText)
            .key("gutter-numbers")
            .font(style)
            .textAlign(.trailing)
            .color(k.c.textFaint)
            .wFull()
        if activeBg != nil && plan.activeNumRange.lowerBound < plan.activeNumRange.upperBound {
            numbers = numbers.spans([
                RichSpan(plan.activeNumRange).color(k.c.textBase),
            ])
        }

        var gutter: El<State> = col()
            .key("gutter")
            .w(plan.gutterWidth)
            .minW(plan.gutterWidth)
            .minH(minInnerH + 2.0 * padY)
            .py(padY)
            .px(padX)
            .bg(k.c.layer01)
            .borderSides(top: 0, right: 1.0, bottom: 0, left: 0, color: k.c.borderMuted)
            .a11yHidden()

        if let bg = activeBg {
            gutter = gutter.child(
                el()
                    .key("gutter-active-line")
                    .pin(top: padY + plan.activeY, right: 0.0, left: 0.0)
                    .h(plan.activeH)
                    .bg(bg)
                    .motion(Spring.none)
                    .motionIntent(.step)
            )
        }

        return gutter.child(numbers)
    }
}
