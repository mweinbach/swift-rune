import Foundation

internal let wasmKeepPages = 32
internal let wasmInputOffset = wasmPageSize
private let wasmSlack = 96
private let wasmRecordsMode: UInt8 = 3

/// Syntax highlighter backed by upstream `@pierre/highlights` (`highlights.wasm`) for all 80
/// upstream languages, with a fallback spec lexer for Swift `.msl`.
public struct Highlighter: Sendable {
    private let pool = WasmPool()

    public init() {}

    /// Capacity of the retained lexer memory, in bytes.
    public var heapBytes: Int { pool.heapBytes }

    /// Return idle lexer memory. A subsequent call reinitializes it on demand.
    public func shrinkIdle() { pool.shrinkIdle() }

    /// Highlights `source` using the lexer for `language`.
    /// Returns ordered, non-overlapping UTF-8 byte-range spans. Empty for `.plain` or empty input.
    public func highlight(_ source: String, language: Language) -> [HighlightSpan] {
        highlightChecked(source, language: language).tokens
    }

    /// A browser may use the universal scanner while a dedicated lexer is
    /// loading or working. Keep provisional tokens out of settled caches.
    /// The native implementation always returns a final answer.
    public func highlightChecked(
        _ source: String, language: Language
    ) -> (tokens: [HighlightSpan], provisional: Bool) {
        guard language != .plain, !source.isEmpty else { return ([], false) }
        if language == .auto { return (AutoScanner.highlight(source), false) }
        if language == .msl {
            var scanner = LexerScanner(source)
            if let spec = LanguageGrammarSpecs.spec(for: .msl) {
                LanguageGrammarSpecs.lex(&scanner, spec: spec, language: .msl)
            }
            return (scanner.spans, false)
        }
        #if os(WASI) && RUNE_BROWSER_ASSETS
        switch browserHighlights(language, source) {
        case .settled(let tokens): return (tokens, false)
        case .pending: return (AutoScanner.highlight(source), true)
        case .synchronous: break
        }
        #endif
        return (pool.highlight(source, language: language), false)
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
    #if os(WASI) && RUNE_BROWSER_ASSETS
    private var browser: HighlightSession?
    private var browserSettledLines = 0
    private var browserGeneration: UInt64 = 0
    #else
    private var storage: StreamStorage?
    #endif
    /// The lines lexed so far, each with its line end.
    private var committedText: String = ""
    /// `committedText`'s runs, then those of the last call's unfinished line.
    private var runs: [HighlightSpan] = []
    /// How many of `runs` are `committedText`'s.
    private var settledCount: Int = 0
    private var autoState = AutoLineState.normal

    public init(language: Language) {
        self.language = language
    }

    /// How many leading UTF-8 bytes of the source have been settled (always ending at a `\n`, or `0`).
    public var settledBytes: Int {
        committedText.utf8.count
    }

    internal var wasmMemoryByteCount: Int? {
        #if os(WASI) && RUNE_BROWSER_ASSETS
        browser?.wasm?.memorySize
        #else
        storage?.wasm.mem.count
        #endif
    }

    internal var tailMemoryByteCount: Int? {
        #if os(WASI) && RUNE_BROWSER_ASSETS
        nil
        #else
        storage?.tail?.mem.count
        #endif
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

        if language == .auto { return lexAuto(source) }
        if language == .msl {
            let (kept, reset) = lexMSLFallback(source)
            return StreamRuns(runs: runs, kept: kept, settled: settledCount, reset: reset)
        }

        #if os(WASI) && RUNE_BROWSER_ASSETS
        return lexBrowser(source)
        #else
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
        #endif
    }

    /// Highlights `source`, carrying lexer state over completed lines when `source` extends them.
    public mutating func highlight(_ source: String) -> [HighlightSpan] {
        highlightRuns(source).all
    }

    #if os(WASI) && RUNE_BROWSER_ASSETS
    // Use the document scanner to replace just the uncommitted tail. This
    // does not require cloning a browser instance's unexported globals.
    private mutating func lexBrowser(_ source: String) -> StreamRuns {
        let latest = webModuleGeneration()
        var reset = browser == nil || latest != browserGeneration || !continues(source)
        if !reset, let length = browser?.byteLen {
            let base = settledBytes
            let tail = String(decoding: source.utf8.dropFirst(base), as: UTF8.self)
            do { try browser?.applyByteEdit(base..<length, tail) }
            catch { reset = true }
        }
        if reset {
            committedText = ""
            settledCount = 0
            browserSettledLines = 0
            browserGeneration = latest
            browser = HighlightSession(language, source, config: .init(maxLineBytes: nil))
        }
        browser?.flush()
        guard let browser, browser.phase == .ready else {
            self.browser = nil
            committedText = ""
            settledCount = 0
            return StreamRuns(runs: [], kept: 0, settled: 0, reset: true)
        }
        let kept = settledCount, previous = settledBytes
        runs.removeLast(runs.count - kept)
        var offset = previous, committed = previous
        var line: [HighlightSpan] = []
        for index in browserSettledLines..<browser.lineCount {
            browser.lineTokensInto(index, &line)
            for run in line {
                let lo = run.utf8Range.lowerBound + offset
                let hi = run.utf8Range.upperBound + offset
                runs.append(.init(utf8Range: lo..<hi, token: run.token))
            }
            let ending = browser.lineEnding(index) ?? .none
            offset += (browser.lineByteLen(index) ?? 0) + ending.lenBytes
            if ending == .lf || ending == .crlf {
                browserSettledLines = index + 1
                settledCount = runs.count
                committed = offset
            }
        }
        committedText.append(utf8Slice(source, from: previous, to: committed))
        return StreamRuns(runs: runs, kept: kept, settled: settledCount, reset: reset)
    }
    #else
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
            pushSpans(into: &runs, source: chunk, records: records, offset: committedBytes)
            trimWasm(storage.wasm)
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
            pushSpans(into: &runs, source: chunk, records: records, offset: linesByte)
            trimWasm(tailWasm)
        }
        return kept
    }

    #endif

    private mutating func lexAuto(_ source: String) -> StreamRuns {
        let reset = !continues(source)
        if reset {
            committedText = ""
            autoState = .normal
            settledCount = 0
        }
        let kept = settledCount
        runs.removeLast(runs.count - kept)
        let previous = settledBytes
        let bytes = Array(source.utf8.dropFirst(previous))
        var state = autoState, start = 0, committed = 0
        while start < bytes.count {
            let (end, next, ending) = AutoScanner.line(in: bytes, from: start)
            var scanner = AutoScanner(Array(bytes[start..<end]), initial: state)
            scanner.scan()
            for run in scanner.runs { runs.append(run.span(at: previous + start)) }
            state = scanner.state.finished
            // A trailing CR can become part of a CRLF in the next chunk.
            if ending == .lf || ending == .crlf {
                settledCount = runs.count
                autoState = state
                committed = next
            }
            start = next
        }
        committedText.append(String(decoding: bytes[..<committed], as: UTF8.self))
        return StreamRuns(runs: runs, kept: kept, settled: settledCount, reset: reset)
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

#if !os(WASI) || !RUNE_BROWSER_ASSETS
/// Gives back the memory past `wasmKeepPages` a large source grew. Above `wasmInputOffset` the
/// memory holds only one call's source and records, which the next call writes before it reads,
/// so the lexers' state (their globals and the first page) carries over.
private func trimWasm(_ wasm: WasmHighlightsModule) {
    let cap = wasmKeepPages * wasmPageSize
    // Allocators can round the requested byte count up by a few words.
    // Do not rebuild an already compact buffer on every streaming append.
    if wasm.mem.count > cap || (wasm.mem.capacity > cap &&
        wasm.mem.capacity - wasm.mem.count >= wasmPageSize) {
        wasm.mem = Array(wasm.mem.prefix(cap))
    }
}

#endif

private final class WasmPool: @unchecked Sendable {
    private let lock = NSLock()
    private var wasm: WasmHighlightsModule?

    var heapBytes: Int { lock.withLock { wasm?.memoryCapacity ?? 0 } }
    func shrinkIdle() { lock.withLock { wasm = nil } }

    func highlight(_ source: String, language: Language) -> [HighlightSpan] {
        lock.lock()
        defer { lock.unlock() }
        #if os(WASI) && RUNE_BROWSER_ASSETS
        guard let module = wasm ?? WasmHighlightsModule() else { return AutoScanner.highlight(source) }
        #else
        let module = wasm ?? WasmHighlightsModule()
        #endif
        wasm = nil
        do {
            let records = try wasmRecords(module, language: language, source: source, stream: nil)
            #if !os(WASI) || !RUNE_BROWSER_ASSETS
            if module.memoryCapacity <= wasmKeepPages * wasmPageSize { wasm = module }
            #endif
            var out: [HighlightSpan] = []
            pushSpans(into: &out, source: source, records: records, offset: 0)
            return out
        } catch {
            wasm = nil
            #if os(WASI) && RUNE_BROWSER_ASSETS
            return AutoScanner.highlight(source)
            #else
            return []
            #endif
        }
    }
}

#if !os(WASI) || !RUNE_BROWSER_ASSETS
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

#endif

internal func readU32LE(_ mem: [UInt8], _ at: Int) -> UInt32 {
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
) throws -> ArraySlice<UInt8> {
    var copy = source
    let len = copy.utf8.count
    guard let ulen = UInt32(exactly: len), len <= Int.max - wasmSlack - wasmPageSize else { try trap() }
    let pagesNeeded = 1 + (len + wasmSlack + wasmPageSize - 1) / wasmPageSize
    let extra = pagesNeeded - wasm.memorySize / wasmPageSize
    if extra > 0, wasm.grow(Int32(extra)) < 0 { try trap() }
    try wasm.write(at: wasmInputOffset, count: len + 1) { buffer in
        copy.withUTF8 { bytes in
            buffer.copyMemory(from: UnsafeRawBufferPointer(bytes))
        }
        buffer[len] = 0
    }
    try wasm.write(at: 0, count: 6) { buffer in
        buffer[0] = language.rawValue
        buffer[1] = wasmRecordsMode
        buffer.storeBytes(of: ulen.littleEndian, toByteOffset: 2, as: UInt32.self)
    }

    switch stream {
    case nil:
        try wasm.highlight()
    case let first?:
        try wasm.highlightStream(first ? 1 : 0)
    }

    let descriptor = try wasm.read(at: 6, count: 8)
    guard let at = Int(exactly: descriptor.lexerWord(at: 0)),
          let byteLen = Int(exactly: descriptor.lexerWord(at: 4)),
          byteLen.isMultiple(of: 8) else { try trap() }
    return try wasm.read(at: at, count: byteLen)
}

internal struct Utf16Cursor {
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

internal func pushSpans(
    into out: inout [HighlightSpan],
    source: String,
    records: ArraySlice<UInt8>,
    offset: Int
) {
    let count = records.count / 8
    out.reserveCapacity(out.count + count)
    var cursor = Utf16Cursor(source)
    var start = 0
    records.withUnsafeBytes { raw in
        for i in 0..<count {
            let base = i * 8
            let unit = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base, as: UInt32.self))
            let type = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + 4, as: UInt32.self))
            guard let endUnit = Int(exactly: unit) else { return }
            let endByte = cursor.byteAt(endUnit)
            if type != 0, endByte > start, type < UInt32(HighlightToken.count),
               let kind = HighlightToken.Kind(rawValue: UInt8(type)) {
                out.append(HighlightSpan(
                    utf8Range: (start + offset)..<(endByte + offset),
                    token: HighlightToken(kind)
                ))
            }
            // Zero and UINT32_MAX records advance the start without emitting ink.
            start = endByte
        }
    }
}
