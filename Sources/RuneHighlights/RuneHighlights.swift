import Foundation

internal let wasmKeepPages = 128
internal let wasmInputOffset = wasmPageSize
private let wasmSlack = 96
private let wasmRecordsMode: UInt8 = 3

/// Syntax highlighter backed by upstream `@pierre/highlights` (`highlights.wasm`) for all 80
/// upstream languages, with a fallback spec lexer for Swift `.msl`.
public struct Highlighter: Sendable {
    private let pool = WasmPool()

    public init() {}

    /// Highlights `source` using the lexer for `language`.
    /// Returns ordered, non-overlapping UTF-8 byte-range spans. Empty for `.plain` or empty input.
    public func highlight(_ source: String, language: Language) -> [HighlightSpan] {
        guard language != .plain, !source.isEmpty else {
            return []
        }
        if language == .msl {
            var scanner = LexerScanner(source)
            if let spec = LanguageGrammarSpecs.spec(for: .msl) {
                LanguageGrammarSpecs.lex(&scanner, spec: spec, language: .msl)
            }
            return scanner.spans
        }
        return pool.highlight(source, language: language)
    }
}

/// A view of a `HighlightStream`'s tokens after one `HighlightStream.highlightRuns(_:)` call:
/// every run of `source`, split into the previously settled prefix that stayed valid, the runs
/// newly settled by this call, and the unfinished last line's runs.
public struct StreamRuns: Sendable, Equatable {
    private let runs: [HighlightSpan]
    /// How many settled runs from the previous call stayed valid (`0` when `reset` is `true`).
    public let kept: Int
    private let settledCount: Int
    /// Whether the stream started over on this call (first call, `source` did not extend the
    /// previously settled lines, or the lexer trapped). When `true`, `kept` is `0`.
    public let reset: Bool

    internal init(runs: [HighlightSpan], kept: Int, settled: Int, reset: Bool) {
        self.runs = runs
        self.kept = kept
        self.settledCount = settled
        self.reset = reset
    }

    /// Every token of `source` in order: previously settled, newly settled, and tail.
    public var all: [HighlightSpan] {
        runs
    }

    /// Every settled run (from finished lines), i.e. `all[..<settled.count]`.
    public var settled: ArraySlice<HighlightSpan> {
        runs[..<settledCount]
    }

    /// The runs newly settled by this call (`all[kept..<settled.count]`).
    public var newlySettled: ArraySlice<HighlightSpan> {
        runs[kept..<settledCount]
    }

    /// The runs of the unfinished final line (after the last `\n`, or all of `source` when it
    /// has no `\n`).
    public var tail: ArraySlice<HighlightSpan> {
        runs[settledCount...]
    }
}

/// Incremental streaming highlighter that carries the WASM lexers' state across newlines, matching
/// full `Highlighter.highlight` output while only lexing newly completed lines plus the active line.
public struct HighlightStream: Sendable {
    public let language: Language
    private var storage: StreamStorage?
    /// The lines lexed so far, each with its line end.
    private var committedText: String = ""
    /// `committedText`'s runs, then those of the last call's unfinished line.
    private var runs: [HighlightSpan] = []
    /// How many of `runs` are `committedText`'s.
    private var settledCount: Int = 0

    public init(language: Language) {
        self.language = language
    }

    /// How many leading UTF-8 bytes of the source have been settled (always ending at a `\n`, or `0`).
    public var settledBytes: Int {
        committedText.utf8.count
    }

    internal var wasmMemoryByteCount: Int? {
        storage?.wasm.mem.count
    }

    internal var tailMemoryByteCount: Int? {
        storage?.tail?.mem.count
    }

    /// Returns `true` when `source` extends the previously settled lines, so `highlight` /
    /// `highlightRuns` lexes only what it adds.
    public func continues(_ source: String) -> Bool {
        !committedText.isEmpty && source.utf8.starts(with: committedText.utf8)
    }

    /// `source`'s tokens without copying previously settled runs when callers consume the view
    /// before the next step. When `source` doesn't extend the settled lines of earlier calls,
    /// the stream starts over (`reset` is `true` and `kept` is `0`).
    public mutating func highlightRuns(_ source: String) -> StreamRuns {
        if language == .plain {
            return StreamRuns(runs: [], kept: 0, settled: 0, reset: true)
        }

        if language == .msl {
            let (kept, reset) = lexMSLFallback(source)
            return StreamRuns(runs: runs, kept: kept, settled: settledCount, reset: reset)
        }

        let reset = !continues(source) || storage == nil
        if reset {
            committedText = ""
            settledCount = 0
            storage = StreamStorage()
        } else if !isKnownUniquelyReferenced(&storage) {
            storage = StreamStorage(copying: storage!)
        }

        guard let active = storage else {
            return StreamRuns(runs: [], kept: 0, settled: 0, reset: true)
        }

        do {
            let kept = try lexWasm(source, storage: active)
            return StreamRuns(runs: runs, kept: kept, settled: settledCount, reset: reset)
        } catch {
            committedText = ""
            runs = []
            settledCount = 0
            storage = nil
            return StreamRuns(runs: [], kept: 0, settled: 0, reset: true)
        }
    }

    /// Highlights `source`, carrying lexer state over completed lines when `source` extends them.
    public mutating func highlight(_ source: String) -> [HighlightSpan] {
        highlightRuns(source).all
    }

    private mutating func lexWasm(_ source: String, storage: StreamStorage) throws -> Int {
        let kept = settledCount
        if runs.count > settledCount {
            runs.removeLast(runs.count - settledCount)
        }
        let linesByte = source.utf8.lastIndex(of: 0x0A).map { idx in
            source.utf8.distance(from: source.utf8.startIndex, to: idx) + 1
        } ?? 0

        let committedBytes = committedText.utf8.count
        if linesByte > committedBytes {
            let chunk = utf8Slice(source, from: committedBytes, to: linesByte)
            let records = try wasmRecords(
                storage.wasm,
                language: language,
                source: chunk,
                stream: committedBytes == 0
            )
            trimWasm(storage.wasm)
            pushSpans(into: &runs, source: chunk, records: records, offset: committedBytes)
            settledCount = runs.count
            committedText.append(chunk)
        }

        let totalBytes = source.utf8.count
        if linesByte < totalBytes {
            let tailWasm: WasmHighlightsModule
            if let existing = storage.tail {
                tailWasm = existing
            } else {
                let fresh = WasmHighlightsModule()
                storage.tail = fresh
                tailWasm = fresh
            }
            tailWasm.resumeFrom(storage.wasm, prefixBytes: wasmInputOffset)
            let chunk = utf8Slice(source, from: linesByte, to: totalBytes)
            let records = try wasmRecords(
                tailWasm,
                language: language,
                source: chunk,
                stream: linesByte == 0
            )
            trimWasm(tailWasm)
            pushSpans(into: &runs, source: chunk, records: records, offset: linesByte)
        }
        return kept
    }

    private mutating func lexMSLFallback(_ source: String) -> (kept: Int, reset: Bool) {
        let reset = !continues(source)
        if reset {
            committedText = ""
            settledCount = 0
        }
        let kept = settledCount
        if runs.count > settledCount {
            runs.removeLast(runs.count - settledCount)
        }
        let whole = Highlighter()
        let linesByte = source.utf8.lastIndex(of: 0x0A).map { idx in
            source.utf8.distance(from: source.utf8.startIndex, to: idx) + 1
        } ?? 0
        let committedBytes = committedText.utf8.count
        if linesByte > committedBytes {
            let chunk = utf8Slice(source, from: committedBytes, to: linesByte)
            for span in whole.highlight(chunk, language: .msl) {
                runs.append(
                    HighlightSpan(
                        utf8Range: (span.utf8Range.lowerBound + committedBytes)..<(span.utf8Range.upperBound + committedBytes),
                        token: span.token
                    )
                )
            }
            settledCount = runs.count
            committedText.append(chunk)
        }
        let tailStart = committedText.utf8.count
        let totalBytes = source.utf8.count
        if tailStart < totalBytes {
            let tail = utf8Slice(source, from: tailStart, to: totalBytes)
            for span in whole.highlight(tail, language: .msl) {
                runs.append(
                    HighlightSpan(
                        utf8Range: (span.utf8Range.lowerBound + tailStart)..<(span.utf8Range.upperBound + tailStart),
                        token: span.token
                    )
                )
            }
        }
        return (kept, reset)
    }
}

/// Gives back the memory past `wasmKeepPages` a large source grew. Above `wasmInputOffset` the
/// memory holds only one call's source and records, which the next call writes before it reads,
/// so the lexers' state (their globals and the first page) carries over.
private func trimWasm(_ wasm: WasmHighlightsModule) {
    let cap = wasmKeepPages * wasmPageSize
    if wasm.mem.count > cap {
        wasm.mem = Array(wasm.mem.prefix(cap))
    }
}

private final class WasmPool: @unchecked Sendable {
    private let lock = NSLock()
    private var wasm: WasmHighlightsModule?

    func highlight(_ source: String, language: Language) -> [HighlightSpan] {
        lock.lock()
        defer { lock.unlock() }
        let module = wasm ?? WasmHighlightsModule()
        wasm = nil
        do {
            let records = try wasmRecords(module, language: language, source: source, stream: nil)
            if module.mem.count <= wasmKeepPages * wasmPageSize {
                wasm = module
            }
            var out: [HighlightSpan] = []
            pushSpans(into: &out, source: source, records: records, offset: 0)
            return out
        } catch {
            wasm = nil
            return []
        }
    }
}

private final class StreamStorage: @unchecked Sendable {
    var wasm: WasmHighlightsModule
    var tail: WasmHighlightsModule?

    init() {
        self.wasm = WasmHighlightsModule()
        self.tail = nil
    }

    init(copying other: StreamStorage) {
        self.wasm = WasmHighlightsModule(copying: other.wasm)
        self.tail = nil
    }
}

private func readU32LE(_ mem: [UInt8], _ at: Int) -> UInt32 {
    UInt32(mem[at])
        | (UInt32(mem[at + 1]) << 8)
        | (UInt32(mem[at + 2]) << 16)
        | (UInt32(mem[at + 3]) << 24)
}

private func utf8Slice(_ source: String, from: Int, to: Int) -> String {
    let utf8 = source.utf8
    let start = utf8.index(utf8.startIndex, offsetBy: from)
    let end = utf8.index(utf8.startIndex, offsetBy: to)
    return String(source[start..<end])
}

internal func wasmRecords(
    _ wasm: WasmHighlightsModule,
    language: Language,
    source: String,
    stream: Bool?
) throws -> [UInt32] {
    var copy = source
    let len = copy.utf8.count
    let pagesNeeded = 1 + (len + wasmSlack + wasmPageSize - 1) / wasmPageSize
    let need = pagesNeeded * wasmPageSize
    if wasm.mem.count < need {
        wasm.mem.append(contentsOf: repeatElement(0 as UInt8, count: need - wasm.mem.count))
    }
    copy.withUTF8 { srcBuf in
        wasm.mem.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else { return }
            if let srcBase = srcBuf.baseAddress, srcBuf.count > 0 {
                dstBase.advanced(by: wasmInputOffset).copyMemory(from: srcBase, byteCount: srcBuf.count)
            }
            dstBase.storeBytes(of: 0 as UInt8, toByteOffset: wasmInputOffset + len, as: UInt8.self)
        }
    }
    wasm.mem[0] = language.rawValue
    wasm.mem[1] = wasmRecordsMode
    let ulen = UInt32(truncatingIfNeeded: len)
    wasm.mem[2] = UInt8(truncatingIfNeeded: ulen)
    wasm.mem[3] = UInt8(truncatingIfNeeded: ulen >> 8)
    wasm.mem[4] = UInt8(truncatingIfNeeded: ulen >> 16)
    wasm.mem[5] = UInt8(truncatingIfNeeded: ulen >> 24)

    switch stream {
    case nil:
        try wasm.highlight()
    case let first?:
        try wasm.highlightStream(first ? 1 : 0)
    }

    let at = Int(readU32LE(wasm.mem, 6))
    let byteLen = Int(readU32LE(wasm.mem, 10))
    guard at + byteLen <= wasm.mem.count else {
        try trap()
    }
    let count = byteLen / 4
    var out: [UInt32] = []
    out.reserveCapacity(count)
    wasm.mem.withUnsafeBytes { raw in
        for i in 0..<count {
            let p = at + i * 4
            let val = UInt32(raw[p])
                | (UInt32(raw[p &+ 1]) << 8)
                | (UInt32(raw[p &+ 2]) << 16)
                | (UInt32(raw[p &+ 3]) << 24)
            out.append(val)
        }
    }
    return out
}

private struct Utf16Cursor {
    private let scalars: String.UnicodeScalarView
    private var index: String.UnicodeScalarView.Index
    private var byteOffset: Int = 0
    private var unitOffset: Int = 0

    init(_ source: String) {
        self.scalars = source.unicodeScalars
        self.index = source.unicodeScalars.startIndex
    }

    mutating func byteAt(_ targetUnit: Int) -> Int {
        if targetUnit < unitOffset {
            index = scalars.startIndex
            byteOffset = 0
            unitOffset = 0
        }
        while index < scalars.endIndex && unitOffset < targetUnit {
            let scalar = scalars[index]
            unitOffset += scalar.utf16.count
            byteOffset += scalar.utf8.count
            index = scalars.index(after: index)
        }
        return byteOffset
    }
}

private func pushSpans(
    into out: inout [HighlightSpan],
    source: String,
    records: [UInt32],
    offset: Int
) {
    out.reserveCapacity(out.count + records.count / 2)
    var cursor = Utf16Cursor(source)
    var start = 0
    var i = 0
    while i + 1 < records.count {
        let endUnit = Int(records[i])
        let ty = records[i + 1]
        i += 2
        if ty == UInt32.max {
            start = cursor.byteAt(endUnit)
            continue
        }
        let endByte = cursor.byteAt(endUnit)
        if ty != 0, endByte > start, ty < UInt32(HighlightToken.count),
           let kind = HighlightToken.Kind(rawValue: UInt8(ty))
        {
            out.append(
                HighlightSpan(
                    utf8Range: (start + offset)..<(endByte + offset),
                    token: HighlightToken(kind)
                )
            )
        }
        start = endByte
    }
}
