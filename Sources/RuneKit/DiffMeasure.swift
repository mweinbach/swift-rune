import Foundation
import Rune

// MARK: - Measured unwrapped line widths (`rune_kit::diff::state::measure`, upstream a916e15cb)

/// Measured horizontal extents of unwrapped diff lines in points, cached per
/// `(TextStyle, fontEpoch)` so horizontal scroll ranges match the active platform font metrics
/// (macOS, Windows, Linux, web), wide characters (CJK/emoji), tabs, tracking, and custom fonts.
enum DiffMeasure {
    /// Cap on exact fallback shaping calls per file for pathological inputs (e.g. thousands of lines
    /// of zero-width characters whose conservative upper bound exceeds their laid-out width).
    static let maxExactMeasures = 256

    typealias AsciiMetrics = (advances: [Float], widest: Float, fixedPitch: Bool)

    private struct MetricsKey: Hashable {
        let font: TextStyle
        let epoch: UInt64
    }

    private final class MetricsCache: @unchecked Sendable {
        let lock = NSLock()
        var ascii: [MetricsKey: AsciiMetrics?] = [:]
        var mono: [MetricsKey: Float] = [:]
    }

    private static let cache = MetricsCache()

    /// `TextMeasure.asciiMetrics(font)` memoised on `(font, fontEpoch())`: the Swift text system shapes all
    /// 95 printable glyphs on every call, while Rust's `ascii_metrics` is cached by the text crate.
    static func asciiMetrics(_ font: TextStyle) -> AsciiMetrics? {
        let key = MetricsKey(font: font, epoch: fontEpoch())
        cache.lock.lock()
        if let hit = cache.ascii[key] {
            cache.lock.unlock()
            return hit
        }
        cache.lock.unlock()
        let metrics = TextMeasure.asciiMetrics(font).flatMap { $0.advances.count >= 95 ? $0 : nil }
        cache.lock.lock()
        if cache.ascii.count > 64 { cache.ascii.removeAll() }
        cache.ascii[key] = .some(metrics)
        cache.lock.unlock()
        return metrics
    }

    /// The advance in points of one monospace column / digit in `font`, from the active text system,
    /// falling back to `0.6 * font.size` when metrics are unavailable (`measure::mono_advance`).
    static func monoAdvance(_ font: TextStyle) -> Float {
        let key = MetricsKey(font: font, epoch: fontEpoch())
        cache.lock.lock()
        if let hit = cache.mono[key] {
            cache.lock.unlock()
            return hit
        }
        cache.lock.unlock()
        let value = computeMonoAdvance(font)
        cache.lock.lock()
        if cache.mono.count > 64 { cache.mono.removeAll() }
        cache.mono[key] = value
        cache.lock.unlock()
        return value
    }

    private static func computeMonoAdvance(_ font: TextStyle) -> Float {
        if let metrics = asciiMetrics(font) {
            let digits = (UInt8(ascii: "0")...UInt8(ascii: "9"))
                .map { metrics.advances[Int($0 - 0x20)] }
                .reduce(Float(0), max)
            if digits.isFinite && digits > 0 {
                return digits
            }
        }
        let w = TextMeasure.measure("0", style: font).x
        return w.isFinite && w > 0 ? w : 0.6 * font.size
    }

    /// Expands tabs in `code` to `tabSize`-column stops identically to
    /// `DiffViewHelpers.formattedCode(code, tabSize:, wrap: false)`, for measuring unwrapped line widths
    /// without allocating spans or pad ranges (`spans::expand_tabs`).
    static func expandTabs(_ code: String, tabSize: Int = 4) -> String {
        guard code.utf8.contains(9) else { return code }
        let step = max(1, tabSize)
        var shown = String()
        shown.reserveCapacity(code.utf8.count + 8)
        var col = 0
        for scalar in code.unicodeScalars {
            shown.unicodeScalars.append(scalar)
            col += 1
            if scalar == "\t" {
                let pad = step - 1 - (col - 1) % step
                shown.append(String(repeating: " ", count: pad))
                col += pad
            }
        }
        return shown
    }

    /// Widest rendered unwrapped code line of every file of `files` in points (`measure::file_max_width`).
    static func fileMaxWidth(_ file: FileDiff, font: TextStyle, ascii: AsciiMetrics?, tabSize: Int = 4) -> Float {
        let monoFamily = font.family == .monospace || font.family == .systemMono
        var bestAscii: (cols: Int, line: String)?
        var bestTabbed: (cols: Int, line: String)?
        var candidates: [(ub: Float, line: String)] = []

        file.forEachLine { line in
            if line.isEmpty { return }
            let bytes = line.utf8
            if let ascii, ascii.fixedPitch {
                if isPrintableASCII(bytes) {
                    let cols = bytes.count
                    if bestAscii.map({ cols > $0.cols }) ?? true {
                        bestAscii = (cols, line)
                    }
                    return
                }
                if isPrintableASCIIOrTab(bytes) {
                    let cols = tabbedColumns(bytes, monoFamily: monoFamily, tabSize: tabSize)
                    if bestTabbed.map({ cols > $0.cols }) ?? true {
                        bestTabbed = (cols, line)
                    }
                    return
                }
                candidates.append((lineUpperBound(line, ascii: (ascii.advances, ascii.widest), fontSize: font.size, monoFamily: monoFamily), line))
            } else {
                candidates.append((lineUpperBound(line, ascii: ascii.map { ($0.advances, $0.widest) }, fontSize: font.size, monoFamily: monoFamily), line))
            }
        }

        var bestW: Float = 0
        if let bestAscii {
            bestW = max(bestW, measureLine(bestAscii.line, font: font, tabSize: tabSize))
        }
        if let bestTabbed {
            bestW = max(bestW, measureLine(bestTabbed.line, font: font, tabSize: tabSize))
        }
        if !candidates.isEmpty {
            candidates.removeAll { $0.ub <= bestW }
            candidates.sort { $0.ub > $1.ub }
            for candidate in candidates.prefix(maxExactMeasures) {
                if candidate.ub <= bestW { break }
                bestW = max(bestW, measureLine(candidate.line, font: font, tabSize: tabSize))
            }
        }
        return bestW
    }

    /// Measures one unwrapped line exactly as `DiffView` lays it out (tabs expanded with
    /// `expandTabs`, then shaped with `TextMeasure.measure`).
    static func measureLine(_ line: String, font: TextStyle, tabSize: Int = 4) -> Float {
        var single = font
        single.wrap = .noWrap
        return TextMeasure.measure(expandTabs(line, tabSize: tabSize), style: single).x
    }

    /// Whether every byte of `s` is printable ASCII (`0x20..<0x7f`).
    static func isPrintableASCII(_ s: String.UTF8View) -> Bool {
        s.allSatisfy { (0x20..<0x7f).contains($0) }
    }

    static func isPrintableASCIIOrTab(_ s: String.UTF8View) -> Bool {
        s.allSatisfy { (0x20..<0x7f).contains($0) || $0 == 9 }
    }

    /// Exact rendered column count of a printable-ASCII-or-tab line in a fixed-pitch font after
    /// `expandTabs` (and `rune-text`'s `mono_tab_stops` when `monoFamily` is true).
    static func tabbedColumns(_ bytes: String.UTF8View, monoFamily: Bool, tabSize: Int = 4) -> Int {
        let step = max(1, tabSize)
        var col = 0
        var mcol = 0
        for b in bytes {
            if b == 9 {
                let pad = step - 1 - (col % step)
                col += 1 + pad
                if monoFamily {
                    mcol += (step - (mcol % step)) + pad
                } else {
                    mcol += 1 + pad
                }
            } else {
                col += 1
                mcol += 1
            }
        }
        return mcol
    }

    /// Conservative upper bound in points for a line's unwrapped rendered width, used to prune exact
    /// `TextMeasure.measure` calls via branch-and-bound.
    static func lineUpperBound(_ line: String, ascii: (advances: [Float], widest: Float)?, fontSize: Float, monoFamily: Bool) -> Float {
        let tabMult: Float = monoFamily ? 7 : 4
        if let ascii {
            let tabW = tabMult * max(ascii.widest, ascii.advances[0])
            let nonAsciiUB = max(ascii.widest, fontSize) * 3
            var sum: Float = 0
            for scalar in line.unicodeScalars {
                let u = scalar.value
                if (0x20..<0x7f).contains(u) {
                    sum += ascii.advances[Int(u - 0x20)]
                } else if scalar == "\t" {
                    sum += tabW
                } else {
                    sum += nonAsciiUB
                }
            }
            return sum * 1.05 + 2
        }
        let charUB = max(fontSize, 1)
        var sum: Float = 0
        for scalar in line.unicodeScalars {
            if scalar == "\t" {
                sum += tabMult * charUB
            } else if scalar.isASCII {
                sum += charUB * 1.5
            } else {
                sum += charUB * 3
            }
        }
        return sum + 2
    }
}

/// Per-file widest unwrapped code line, cached on `(font, fontEpoch, tabSize)` (`DiffState::file_widths`).
final class DiffMeasuredWidths: @unchecked Sendable {
    private struct Key: Equatable {
        let font: TextStyle
        let epoch: UInt64
        let tabSize: Int
    }

    private let lock = NSLock()
    private var key: Key?
    private var widths: [Float] = []

    func width(file: Int, files: [FileDiff], font: TextStyle, tabSize: Int) -> Float {
        let k = Key(font: font, epoch: fontEpoch(), tabSize: tabSize)
        lock.lock()
        if key == k {
            defer { lock.unlock() }
            return widths.indices.contains(file) ? widths[file] : 0
        }
        lock.unlock()
        let ascii = DiffMeasure.asciiMetrics(font)
        let measured = files.map { DiffMeasure.fileMaxWidth($0, font: font, ascii: ascii, tabSize: tabSize) }
        lock.lock()
        key = k
        widths = measured
        lock.unlock()
        return measured.indices.contains(file) ? measured[file] : 0
    }
}

extension FileDiff {
    /// Calls `body` with every code line this file can display (its hunk lines and, when expandable,
    /// its stored old and new texts). Files with no hunks display only a note row, so `body` is not
    /// called for them (`FileDiff::for_each_line`).
    func forEachLine(_ body: (String) -> Void) {
        guard !hunks.isEmpty else { return }
        for hunk in hunks {
            for line in hunk.lines { body(line.text) }
        }
        if let source {
            for line in source.oldLines { body(line) }
            for line in source.newLines { body(line) }
        }
    }
}

extension DiffState {
    /// Widest rendered unwrapped code line of `file` in points for `font`, cached on
    /// `(font, fontEpoch())` so unchanged frames do an O(1) lookup (`DiffState::file_code_width`).
    func fileCodeWidth(file: Int, font: TextStyle, tabSize: Int = 4) -> Float {
        measuredWidths.width(file: file, files: files, font: font, tabSize: tabSize)
    }
}
