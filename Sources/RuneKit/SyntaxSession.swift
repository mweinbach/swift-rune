import Foundation
import Rune
import RuneHighlights
import RunePerf

public struct LineHighlights: Sendable, Equatable {
    public let revision: UInt64
    public let status: LineStatus
    public let highlights: [SyntaxHighlight]

    public init(revision: UInt64, status: LineStatus, highlights: [SyntaxHighlight]) {
        self.revision = revision
        self.status = status
        self.highlights = highlights
    }
}

/// Incrementally lex an entire file without the one-shot highlighter's source and token
/// limits. Queries are line-relative UTF-8 ranges. Sessions can travel between a worker
/// and the UI. A snapshot of the underlying lexer shares storage until the next edit.
public final class SyntaxSession: @unchecked Sendable {
    private let lock = NSLock()
    private var lexer: HighlightSession
    private var scratch: [HighlightSpan] = []
    private let lease: MemoryLease

    public convenience init(language: String?, source: String, config: SessionConfig = .init()) {
        self.init(language: language, source: source, config: config, gauge: Syntax.memoryGauge)
    }

    public convenience init(_ language: String?, _ source: String, config: SessionConfig = .init()) {
        self.init(language: language, source: source, config: config)
    }

    public static func forPath(_ path: String, source: String, config: SessionConfig = .init()) -> SyntaxSession {
        SyntaxSession(language: Syntax.langForPath(path), source: source, config: config)
    }

    internal init(language: String?, source: String, config: SessionConfig = .init(), gauge: MemoryGauge) {
        lexer = HighlightSession(Self.resolve(language), source, config: config)
        lease = .empty(gauge: gauge)
        syncLease()
    }

    private static func resolve(_ language: String?) -> Language {
        language.map(Language.fromNameOrAuto) ?? .plain
    }

    private var bytes: Int { lexer.memoryBytes + scratch.capacity * MemoryLayout<HighlightSpan>.stride }
    private func syncLease() { lease.set(Int64(bytes)) }

    private func updating<Result>(_ body: (inout HighlightSession) throws -> Result) rethrows -> Result {
        try lock.withLock {
            defer { syncLease() }
            return try body(&lexer)
        }
    }

    public var inner: HighlightSession { lock.withLock { lexer } }
    public var langName: String { lock.withLock { lexer.language.name } }
    public var revision: UInt64 { lock.withLock { lexer.revision } }
    public var stamp: SessionStamp { lock.withLock { lexer.stamp } }
    public var phase: SessionPhase { lock.withLock { lexer.phase } }
    public var config: SessionConfig {
        get { lock.withLock { lexer.config } }
        set { setConfig(newValue) }
    }
    public var isPending: Bool { lock.withLock { lexer.isPending } }
    public var isEvicted: Bool { lock.withLock { lexer.isEvicted } }
    public var isFaulted: Bool { lock.withLock { lexer.isFaulted } }
    public var lineCount: Int { lock.withLock { lexer.lineCount } }
    public var byteLen: Int { lock.withLock { lexer.byteLen } }
    public var memoryBytes: Int { lock.withLock { bytes } }
    public var text: String { lock.withLock { lexer.text } }
    internal var scratchCapacity: Int { lock.withLock { scratch.capacity } }
    internal var leasedBytes: Int { Int(lease.bytes) }

    public func setConfig(_ config: SessionConfig) { updating { $0.setConfig(config) } }
    public func setLang(_ language: String?) { updating { $0.setLang(Self.resolve(language)) } }
    public func reset(_ source: String) { updating { $0.reset(source) } }
    public func resetWithLang(_ language: String?, _ source: String) {
        updating { $0.resetWithLang(Self.resolve(language), source) }
    }

    public func evict() {
        lock.withLock {
            lexer.evict()
            scratch = []
            syncLease()
        }
    }

    @discardableResult
    public func compactIfBloated() -> Bool { updating { $0.compactIfBloated() } }
    @discardableResult
    public func compact() -> Bool { updating { $0.compact() } }

    /// Freeze settled lines without changing tokens, text or the edit revision.
    /// Releases the live browser guest and raw token scratch. The next
    /// real mutation transparently restores incremental state.
    @discardableResult
    public func freezeIfReady() -> Bool {
        lock.withLock {
            guard lexer.freezeIfReady() else { return false }
            scratch = []
            syncLease()
            return true
        }
    }
    public var isCompact: Bool { lock.withLock { lexer.isCompact } }

    @discardableResult
    public func updateWebLexer() -> Bool { updating { $0.updateWebLexer() } }

    public func shrinkScratch() {
        lock.withLock {
            scratch = []
            syncLease()
        }
    }

    @discardableResult
    public func applyEdit(_ edit: SessionEdit) throws -> EditReport {
        try updating { try $0.applyEdit(edit) }
    }
    @discardableResult
    public func applyEdits(_ edits: [SessionEdit]) throws -> EditReport {
        try updating { try $0.applyEdits(edits) }
    }
    @discardableResult
    public func applyByteEdit(_ range: Range<Int>, _ newText: String) throws -> EditReport {
        try updating { try $0.applyByteEdit(range, newText) }
    }
    @discardableResult
    public func step(_ viewportLines: Range<Int>, budget: StepBudget = .default) -> StepResult {
        updating { $0.step(viewportLines, budget: budget) }
    }
    @discardableResult
    public func flushThrough(_ endLine: Int) -> StepResult { updating { $0.flushThrough(endLine) } }
    @discardableResult
    public func flush() -> StepResult { updating { $0.flush() } }

    public func isViewportReady(_ lines: Range<Int>) -> Bool { lock.withLock { lexer.isViewportReady(lines) } }
    public func lineStatus(_ line: Int) -> LineStatus? { lock.withLock { lexer.lineStatus(line) } }
    public func lineText(_ line: Int) -> String? { lock.withLock { lexer.lineText(line) } }
    public func lineEnding(_ line: Int) -> LineEnding? { lock.withLock { lexer.lineEnding(line) } }
    public func lineByteOffset(_ line: Int) -> Int? { lock.withLock { lexer.lineByteOffset(line) } }

    private func highlightsLocked(_ line: Int, _ out: inout [SyntaxHighlight]) -> LineStatus? {
        out.removeAll(keepingCapacity: true)
        guard let status = lexer.lineTokensInto(line, &scratch) else { return nil }
        // Pending lines may still contain the last revision's usable token runs.
        if status != .plain {
            for token in scratch {
                guard let kind = Syntax.kind(for: token.token) else { continue }
                let range = token.utf8Range
                if let prior = out.last, prior.paint == .kind(kind), prior.range.upperBound == range.lowerBound {
                    out[out.count - 1].range = prior.range.lowerBound..<range.upperBound
                } else {
                    out.append(.init(range: range, paint: .kind(kind)))
                }
            }
        }
        let count = scratch.count
        if scratch.capacity > 4096 && count * 4 < scratch.capacity {
            scratch = []
            scratch.reserveCapacity(max(4096, count * 2))
        }
        syncLease()
        return status
    }

    public func lineHighlightsInto(_ line: Int, _ out: inout [SyntaxHighlight]) -> LineStatus? {
        lock.withLock { highlightsLocked(line, &out) }
    }

    private func lineLocked(_ line: Int) -> LineHighlights? {
        var out: [SyntaxHighlight] = []
        guard let status = highlightsLocked(line, &out) else { return nil }
        return .init(revision: lexer.revision, status: status, highlights: out)
    }

    public func lineHighlights(_ line: Int) -> LineHighlights? { lock.withLock { lineLocked(line) } }

    public func lineSpans(
        _ line: Int, theme: SyntaxTheme, baseOffset: Int = 0
    ) -> (status: LineStatus, spans: [RichSpan])? {
        lineCertifiedSpans(line, theme: theme, baseOffset: baseOffset).map { ($0.status, $0.spans.asSlice) }
    }

    public func lineCertifiedSpans(
        _ line: Int, theme: SyntaxTheme, baseOffset: Int = 0
    ) -> (status: LineStatus, spans: CertifiedSpans)? {
        guard let line = lineHighlights(line) else { return nil }
        return (line.status, theme.certifiedSpans(line.highlights, offset: baseOffset))
    }

    /// All returned lines belong to the same revision, even during concurrent edits.
    public func viewportHighlights(_ lines: Range<Int>) -> [(line: Int, highlights: LineHighlights)] {
        lock.withLock {
            let lower = min(max(0, lines.lowerBound), lexer.lineCount)
            let upper = min(max(lower, lines.upperBound), lexer.lineCount)
            return (lower..<upper).compactMap { index in
                lineLocked(index).map { (index, $0) }
            }
        }
    }
}
