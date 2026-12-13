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
    static func fileMaxWidth(_ file: FileDiff, font: TextStyle, ascii: AsciiMetrics?, tabSize: Int = 4, includeZeroHunk: Bool = false) -> Float {
        let monoFamily = font.family == .monospace || font.family == .systemMono
        var bestAscii: (cols: Int, line: String)?
        var bestTabbed: (cols: Int, line: String)?
        var candidates: [(ub: Float, line: String)] = []

        file.forEachLine(includeZeroHunk: includeZeroHunk) { line in
            if line.isEmpty { return }
            let (prefix, truncated) = DiffViewHelpers.truncateShapedLine(line)
            let bytes = prefix.utf8
            if let ascii, ascii.fixedPitch {
                if isPrintableASCII(bytes) {
                    let cols = bytes.count + (truncated ? 1 : 0)
                    if bestAscii.map({ cols > $0.cols }) ?? true {
                        bestAscii = (cols, line)
                    }
                    return
                }
                if isPrintableASCIIOrTab(bytes) {
                    let cols = tabbedColumns(bytes, monoFamily: monoFamily, tabSize: tabSize, rawOver: truncated)
                    if bestTabbed.map({ cols > $0.cols }) ?? true {
                        bestTabbed = (cols, line)
                    }
                    return
                }
                candidates.append((lineUpperBound(prefix, rawOver: truncated, ascii: (ascii.advances, ascii.widest), fontSize: font.size, monoFamily: monoFamily), line))
            } else {
                candidates.append((lineUpperBound(prefix, rawOver: truncated, ascii: ascii.map { ($0.advances, $0.widest) }, fontSize: font.size, monoFamily: monoFamily), line))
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

    /// Uses the same tab stops and display cap as the unwrapped code view.
    static func shapedUnwrappedLine(_ line: String, tabSize: Int = 4) -> String {
        DiffViewHelpers.prepareCode(line, tabSize: tabSize, wrap: false).text
    }

    static func measureLine(_ line: String, font: TextStyle, tabSize: Int = 4) -> Float {
        var single = font
        single.wrap = .noWrap
        return TextMeasure.measure(shapedUnwrappedLine(line, tabSize: tabSize), style: single).x
    }

    /// Whether every byte of `s` is printable ASCII (`0x20..<0x7f`).
    static func isPrintableASCII(_ s: String.UTF8View) -> Bool {
        s.allSatisfy { (0x20..<0x7f).contains($0) }
    }

    static func isPrintableASCIIOrTab(_ s: String.UTF8View) -> Bool {
        s.allSatisfy { (0x20..<0x7f).contains($0) || $0 == 9 }
    }

    /// Column count after tab expansion, the display cap and the optional
    /// ellipsis. A tab remains one source byte even when its padding is cut.
    static func tabbedColumns(
        _ bytes: String.UTF8View, monoFamily: Bool, tabSize: Int = 4, rawOver: Bool = false
    ) -> Int {
        let step = max(1, min(tabSize, DiffViewHelpers.maxShapedLineBytes + 1))
        let limit = DiffViewHelpers.maxShapedLineBytes
        var bytesShown = 0
        var columns = 0
        var truncated = rawOver
        for b in bytes {
            let desired = b == 9 ? step - bytesShown % step : 1
            let shown = min(desired, limit - bytesShown)
            if shown > 0 {
                bytesShown += shown
                columns += b == 9 && monoFamily ? step - columns % step + shown - 1 : shown
            }
            if shown < desired { truncated = true; break }
        }
        return columns + (truncated ? 1 : 0)
    }

    /// Conservative upper bound in points for a line's unwrapped rendered width, used to prune exact
    /// `TextMeasure.measure` calls via branch-and-bound.
    static func lineUpperBound(_ line: String, rawOver: Bool = false, ascii: (advances: [Float], widest: Float)?, fontSize: Float, monoFamily: Bool) -> Float {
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
            if rawOver { sum += nonAsciiUB }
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
        if rawOver { sum += charUB * 3 }
        return sum + 2
    }
}

/// Per-file widest unwrapped code line, cached on `(font, fontEpoch, tabSize)` (`DiffState::file_widths`).
final class DiffMeasuredWidths: @unchecked Sendable {
    private struct Key: Equatable {
        let font: TextStyle
        let epoch: UInt64
        let tabSize: Int
        let editing: Int?
    }

    private let lock = NSLock()
    private var key: Key?
    private var widths: [Float] = []

    func width(file: Int, files: [FileDiff], attached: [Int: DiffSourceLines], font: TextStyle, tabSize: Int, editing: Int?) -> Float {
        let k = Key(font: font, epoch: fontEpoch(), tabSize: tabSize, editing: editing)
        lock.lock()
        if key == k {
            defer { lock.unlock() }
            return widths.indices.contains(file) ? widths[file] : 0
        }
        lock.unlock()
        let ascii = DiffMeasure.asciiMetrics(font)
        let measured = files.enumerated().map { index, file in
            var candidate = file
            if file.source == nil, let lines = attached[index] {
                var source = DiffSource(old: "", new: "")
                source.new = lines
                candidate.source = source
            }
            return DiffMeasure.fileMaxWidth(candidate, font: font, ascii: ascii, tabSize: tabSize, includeZeroHunk: editing == index)
        }
        lock.lock()
        key = k
        widths = measured
        lock.unlock()
        return measured.indices.contains(file) ? measured[file] : 0
    }
}

extension DiffState {
    /// Widest rendered unwrapped code line of `file` in points for `font`, cached on
    /// `(font, fontEpoch())` so unchanged frames do an O(1) lookup (`DiffState::file_code_width`).
    func fileCodeWidth(file: Int, font: TextStyle, tabSize: Int = 4) -> Float {
        measuredWidths.width(file: file, files: files, attached: attachedLines, font: font, tabSize: tabSize, editing: editing)
    }
}
