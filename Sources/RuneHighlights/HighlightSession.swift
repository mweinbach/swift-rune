/// Incremental lexer for a document or one side of a diff. Work is ordered by
/// line because a multiline string or comment can affect every following line.
/// A step first finishes the requested viewport, then resumes background work
/// on the next call. Copies share the arena until a step or edit mutates it.
public struct HighlightSession: Sendable {
    public static let lexerDigest = "cf5fc4d83e7c1ddab19d163de096f787f87efe61504909aa469434f61ef51e2e"

    public private(set) var language: Language
    public var lang: Language { language }
    public var config: SessionConfig
    public private(set) var revision: UInt64 = 0
    public private(set) var phase: SessionPhase = .ready
    public private(set) var lineCount = 0
    public private(set) var byteLen = 0
    public var stamp: SessionStamp {
        let fallback = auto != nil && language != .auto
        return .init(lexerDigest: fallback ? Self.lexerDigest + ":auto-fallback" : Self.lexerDigest,
                     language: language, revision: revision)
    }
    public var isPending: Bool { nextPendingLine != nil }
    public var isEvicted: Bool { phase == .evicted }
    public var isFaulted: Bool { phase == .faulted }
    public var nextPendingLine: Int? {
        if case .pending(let line, _) = phase { return line }
        return nil
    }

    // The liveLine* and liveStats exports are read-only. Never call a mutating
    // export until the arena belongs uniquely to this value.
    internal private(set) var wasm: WasmHighlightsModule?
    internal private(set) var plain: PlainDocument?
    internal private(set) var auto: AutoDocument?
    internal private(set) var frozen: CompactDocument?
    private var freezeBlockedAt: UInt64?

    /// A settled, immutable snapshot. Real edits automatically recreate
    /// the live scanner. Invalid edits and no-ops leave it untouched.
    public var isCompact: Bool { frozen != nil }
    #if os(WASI) && RUNE_BROWSER_ASSETS
    private var webGenerationChecked: UInt64 = 0
    #endif
    private var scannedBytes = 0
    private var floorCapacity: Int?
    private var floorBytes = 0

    public init(language: Language, source: String, config: SessionConfig = .init()) {
        self.language = language
        self.config = config
        load(source)
    }

    public init(_ language: Language, _ source: String, config: SessionConfig = .init()) {
        self.init(language: language, source: source, config: config)
    }

    public var memoryBytes: Int {
        if let wasm { return wasm.mem.capacity }
        return frozen?.memoryBytes ?? auto?.memoryBytes ?? plain?.memoryBytes ?? 0
    }

    internal mutating func bumpRevision() {
        if revision < .max { revision += 1 }
    }

    private mutating func release(_ next: SessionPhase) {
        wasm = nil
        plain = nil
        auto = nil
        frozen = nil
        freezeBlockedAt = nil
        phase = next
        scannedBytes = 0
        lineCount = 0
        byteLen = 0
        floorBytes = 0
        floorCapacity = nil
    }

    private mutating func load(_ source: String) {
        release(.ready)
        let length = source.utf8.count
        if language == .auto {
            installAuto(source)
            return
        }
        if language == .plain || language == .msl {
            let doc = PlainDocument(source, highlightMSL: language == .msl)
            plain = doc
            lineCount = doc.lines.count
            byteLen = length
            return
        }
        guard let len = Int32(exactly: length) else { phase = .faulted; return }
        #if os(WASI) && RUNE_BROWSER_ASSETS
        webGenerationChecked = webReadyGeneration()
        guard let module = WasmHighlightsModule() else {
            installAuto(source)
            return
        }
        #else
        let module = WasmHighlightsModule()
        #endif
        do {
            let ptr = try module.liveStage(len)
            let offset = Int(UInt32(bitPattern: ptr))
            guard offset <= module.mem.count - length else { throw WasmTrap.trap }
            module.mem.replaceSubrange(offset..<(offset + length), with: source.utf8)
            try module.liveInitDoc(ptr, len, Int32(language.rawValue))
            wasm = module
            byteLen = length
            lineCount = Int(try module.liveLineCount())
            floorBytes = length
            try refreshCursor(module)
        } catch {
            #if os(WASI) && RUNE_BROWSER_ASSETS
            release(.ready)
            installAuto(source)
            #else
            release(.faulted)
            #endif
        }
    }

    private mutating func installAuto(_ source: String) {
        let doc = AutoDocument(source)
        auto = doc
        lineCount = doc.lines.count
        byteLen = doc.byteLength
        phase = doc.phase
    }

    internal mutating func replaceAuto(_ edits: [Resolved]) -> [LineChange] {
        guard let changes = auto?.apply(edits) else { return [] }
        lineCount = auto!.lines.count
        byteLen = auto!.byteLength
        phase = auto!.phase
        return changes
    }

    public mutating func reset(_ source: String) {
        bumpRevision()
        load(source)
    }

    public mutating func resetWithLang(_ language: Language, _ source: String) {
        self.language = language
        reset(source)
    }

    public mutating func setLang(_ language: Language) {
        guard self.language != language else { updateWebLexer(); return }
        if isEvicted || isFaulted {
            self.language = language
            bumpRevision()
        } else {
            resetWithLang(language, text)
        }
    }

    /// Try a dedicated browser grammar once per generation without
    /// disturbing an in-progress fallback scan on failure.
    @discardableResult
    public mutating func updateWebLexer() -> Bool {
        #if os(WASI) && RUNE_BROWSER_ASSETS
        let latest = webReadyGeneration()
        if auto != nil, language != .auto, latest != 0, latest != webGenerationChecked {
            webGenerationChecked = latest
            var fresh = Self(language, text, config: config)
            guard fresh.wasm != nil else { return false }
            fresh.revision = revision
            fresh.bumpRevision()
            self = fresh
            return true
        }
        #endif
        return false
    }

    public mutating func setConfig(_ value: SessionConfig) { config = value }

    public mutating func evict() {
        guard !isEvicted else { return }
        release(.evicted)
        bumpRevision()
    }

    internal mutating func fault() {
        release(.faulted)
        bumpRevision()
    }

    internal mutating func uniqueLexer() throws -> WasmHighlightsModule {
        if !isKnownUniquelyReferenced(&wasm) {
            #if os(WASI) && RUNE_BROWSER_ASSETS
            // Guest globals are private to the WebAssembly instance. Fork by
            // replaying the committed prefix and current slice, preserving
            // the original value's lexical state and pending cursor.
            let target = nextPendingLine ?? lineCount
            var fresh = Self(language, text, config: config)
            guard fresh.wasm != nil else { throw WasmTrap.trap }
            fresh.flushThrough(target)
            if scannedBytes > 0 { fresh.step(0..<(target + 1), budget: .bytes(scannedBytes)) }
            guard fresh.phase == phase else { throw WasmTrap.trap }
            wasm = fresh.wasm
            #else
            wasm = WasmHighlightsModule(copying: wasm!)
            #endif
        }
        guard let wasm else { throw WasmTrap.trap }
        return wasm
    }

    private mutating func refreshCursor(_ module: WasmHighlightsModule) throws {
        scannedBytes = 0
        if try module.liveStats(9) != 0 {
            let next = Int(try module.liveStats(10))
            guard (0..<lineCount).contains(next) else { throw WasmTrap.trap }
            phase = .pending(nextLine: next, midLine: false)
        } else {
            phase = .ready
            if floorCapacity == nil || byteLen > floorBytes {
                floorCapacity = module.mem.capacity
                floorBytes = byteLen
            }
        }
    }

    private func shouldCompact(allowChurn: Bool) -> Bool {
        guard let cap = wasm?.mem.capacity else { return false }
        let minimum = 2 * 1024 * 1024
        guard cap > minimum else { return false }
        // The estimate includes live scanner descriptors, text, and slack.
        // A token-dense but unchanged file must not rebuild on every step.
        let threshold = max(minimum, (byteLen * 2 + lineCount * 144 + 512 * 1024) * 2)
        if byteLen <= floorBytes / 2 { return cap > threshold }
        guard allowChurn, let floorCapacity else { return false }
        return cap > max(threshold, floorCapacity * 2)
    }

    /// Drop the live arena only if all lines have settled and the packed
    /// snapshot saves space. This preserves the revision and display policy.
    @discardableResult
    public mutating func freezeIfReady() -> Bool {
        guard wasm != nil, phase == .ready, freezeBlockedAt != revision else { return false }
        guard let snapshot = CompactDocument(self), snapshot.memoryBytes < memoryBytes else {
            freezeBlockedAt = revision
            return false
        }
        frozen = snapshot
        wasm = nil
        floorCapacity = nil
        floorBytes = 0
        return true
    }

    internal mutating func thawForEdit() throws {
        guard let frozen else { return }
        var live = Self(language, frozen.text, config: config)
        live.flush()
        guard live.phase == .ready, live.wasm != nil else {
            fault()
            throw EditError.faulted
        }
        live.revision = revision
        self = live
    }

    @discardableResult
    public mutating func compactIfBloated() -> Bool {
        shouldCompact(allowChurn: !isPending) && compact()
    }

    @discardableResult
    public mutating func compact() -> Bool {
        guard let cap = wasm?.mem.capacity else { return false }
        var replacement = Self(language, text, config: config)
        guard let candidate = replacement.wasm, candidate.mem.capacity < cap else { return false }
        replacement.revision = revision
        replacement.bumpRevision()
        self = replacement
        return true
    }

    internal mutating func finishEdit(_ module: WasmHighlightsModule, length: Int) throws -> Bool {
        byteLen = length
        lineCount = Int(try module.liveLineCount())
        if floorCapacity == nil || (length > floorBytes && length >= floorBytes * 2) {
            floorCapacity = nil
            floorBytes = max(length, floorBytes)
        }
        try refreshCursor(module)
        if shouldCompact(allowChurn: floorCapacity != nil) {
            load(text)
            if isFaulted { throw EditError.faulted }
            return true
        }
        return false
    }

    internal mutating func replacePlain(_ bytes: [UInt8]) {
        load(String(decoding: bytes, as: UTF8.self))
    }

    public func isViewportReady(_ lines: Range<Int>) -> Bool {
        if isFaulted || isEvicted { return false }
        return (nextPendingLine ?? lineCount) >= min(lineCount, lines.upperBound)
    }

    private func result(_ lines: Int, _ bytes: Int, _ viewportEnd: Int, _ start: Int?) -> StepResult {
        let end = nextPendingLine ?? lineCount
        let settled = start.flatMap { end > $0 ? $0..<end : nil }
        return .init(revision: revision, linesProcessed: lines, bytesProcessed: bytes,
                     viewportReady: !isEvicted && !isFaulted && end >= viewportEnd,
                     pending: isPending, nextPendingLine: nextPendingLine, settledLines: settled)
    }

    @discardableResult
    public mutating func step(_ viewportLines: Range<Int>, budget: StepBudget = .default) -> StepResult {
        updateWebLexer()
        let viewportEnd = min(lineCount, max(0, viewportLines.upperBound))
        guard let start = nextPendingLine, budget.maxLines > 0, budget.maxBytes > 0 else {
            return result(0, 0, viewportEnd, nil)
        }
        let target = start < viewportEnd ? viewportEnd : lineCount
        if let work = auto?.step(until: target, budget: budget) {
            phase = auto!.phase
            return result(work.lines, work.bytes, viewportEnd, start)
        }
        var lines = 0, bytes = 0
        do {
            let module = try uniqueLexer()
            while let line = nextPendingLine, line < target, lines < budget.maxLines, bytes < budget.maxBytes {
                let length = Int(try module.liveLineByteLen(Int32(line))) +
                    LineEnding(flags: try module.liveLineFlags(Int32(line))).lenBytes
                let remaining = budget.maxBytes - bytes
                let partial = length - scannedBytes > remaining
                let chunk = partial ? Int32(clamping: remaining) : 0
                let scanned = scannedBytes
                _ = try module.liveRun(1, Int32(target), chunk)
                try refreshCursor(module)
                if nextPendingLine == line {
                    guard chunk > 0 else { throw WasmTrap.trap }
                    scannedBytes = min(length, scanned + Int(chunk))
                    phase = .pending(nextLine: line, midLine: true)
                    bytes += Int(chunk)
                    break
                }
                lines += 1
                bytes += min(remaining, max(0, length - scanned))
            }
            return result(lines, bytes, viewportEnd, start)
        } catch {
            fault()
            return result(0, 0, viewportEnd, nil)
        }
    }

    /// Unlike step, flushThrough does not do background work once the target settles.
    @discardableResult
    public mutating func flushThrough(_ endLine: Int) -> StepResult {
        updateWebLexer()
        let end = min(lineCount, max(0, endLine))
        guard let next = nextPendingLine, next < end else { return result(0, 0, end, nil) }
        return step(0..<end, budget: .unbounded)
    }

    @discardableResult
    public mutating func flush() -> StepResult { flushThrough(lineCount) }
}
