import Rune
import RuneHighlights
import RunePerf

extension Syntax {
    /// Rolling byte identity for the immutable prefix. Keep just two 64-byte
    /// windows and the hash in addition to the lexer's editable line store.
    internal struct SettledPrefixHash {
        private static let mulA: UInt64 = 0x517c_c1b7_2722_0a95
        private static let mulB: UInt64 = 0x94d0_49bb_1331_11eb
        private var a: UInt64 = 0x9e37_79b9_7f4a_7c15
        private var b: UInt64 = 0xc2b2_ae3d_27d4_eb4f
        private var word: UInt64 = 0
        private var remainder = 0

        private mutating func mix(_ w: UInt64) {
            a = ((a << 5 | a >> 59) ^ w) &* Self.mulA
            b = ((b >> 11 | b << 53) ^ (w &* Self.mulA)) &* Self.mulB
        }

        private mutating func push(_ byte: UInt8) {
            word |= UInt64(byte) << (remainder * 8)
            remainder += 1
            if remainder == 8 {
                mix(word)
                word = 0
                remainder = 0
            }
        }

        mutating func update(_ bytes: UnsafeBufferPointer<UInt8>) {
            var i = 0
            while i < bytes.count && remainder > 0 {
                push(bytes[i])
                i += 1
            }
            let raw = UnsafeRawBufferPointer(bytes)
            while i + 8 <= bytes.count {
                mix(UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)))
                i += 8
            }
            while i < bytes.count {
                push(bytes[i])
                i += 1
            }
        }

        func finish() -> (UInt64, UInt64) {
            var a = self.a
            var b = self.b
            if remainder > 0 {
                a = ((a << 5 | a >> 59) ^ word ^ UInt64(remainder)) &* Self.mulA
                b = ((b >> 11 | b << 53) ^ (word &* Self.mulA) ^ UInt64(remainder) << 32) &* Self.mulB
            }
            a = (a ^ (a >> 33)) &* 0xff51_afd7_ed55_8ccd
            b = (b ^ (b >> 30)) &* 0xbf58_476d_1ce4_e5b9
            return (a ^ (a >> 33), b ^ (b >> 27))
        }
    }

    /// Settled lines end at LF. A final CR remains replaceable when the
    /// next fragment completes a CRLF. Compare the original UTF-8 spelling.
    internal final class CachedStream {
        private final class Themed {
            let theme: SyntaxTheme
            let offset: Int
            let compact: Bool
            var spans: CertifiedSpans
            var colors: [ColorSpan] = []

            init(_ theme: SyntaxTheme, offset: Int, count: Int, compact: Bool = false) {
                self.theme = theme
                self.offset = offset
                self.compact = compact
                spans = CertifiedSpans(capacity: compact ? 0 : count)
                if compact { colors.reserveCapacity(count) }
            }

            func clear() {
                if compact { colors.removeAll(keepingCapacity: true) } else { spans.clear() }
            }

            func truncate(_ count: Int) {
                if compact {
                    if count < colors.count { colors.removeLast(colors.count - count) }
                } else {
                    spans.truncate(count)
                }
            }

            func shrink(to minimum: Int) {
                if !compact {
                    let target = max(minimum, 2 * spans.count)
                    if spans.capacity > target * 2 { spans.shrinkTo(target) }
                } else {
                    let target = max(minimum, 2 * colors.count)
                    if colors.capacity > target * 2 {
                        var smaller: [ColorSpan] = []
                        smaller.reserveCapacity(target)
                        smaller.append(contentsOf: colors)
                        colors = smaller
                    }
                }
            }

            var bytes: Int {
                colors.capacity * MemoryLayout<ColorSpan>.stride + spans.capacity * MemoryLayout<RichSpan>.stride
            }
        }

        let language: Language
        private let session: SyntaxSession
        private var settledHash = SettledPrefixHash()
        private var head: [UInt8] = []
        private var tail: [UInt8] = []
        var idleTrims = 0
        private var lineScratch: [SyntaxHighlight] = []
        private var settledLines = 0
        private var settled = 0
        private var capped = false
        private var themed: Themed?
        private(set) var highlights: [SyntaxHighlight] = []
        private(set) var settledBytes = 0
        private(set) var commit = commitGeneration()

        init(language: Language, code: String) {
            self.language = language
            session = SyntaxSession(language.name, code, config: .init(maxLineBytes: nil))
            flushAndCollect(code)
        }

        var extraBytes: Int {
            head.capacity + tail.capacity
                + (highlights.capacity + lineScratch.capacity) * MemoryLayout<SyntaxHighlight>.stride
                + (themed?.bytes ?? 0)
        }

        var bytes: Int { session.memoryBytes + extraBytes }

        func continues(_ code: String) -> Bool {
            guard settledBytes > 0, code.utf8.count >= settledBytes, !session.isFaulted else { return false }
            var text = code
            return text.withUTF8 { bytes in
                let prefix = bytes.prefix(settledBytes)
                guard prefix.starts(with: head), prefix.suffix(tail.count).elementsEqual(tail) else { return false }
                var hash = SettledPrefixHash()
                hash.update(UnsafeBufferPointer(rebasing: prefix))
                let matches = hash.finish() == settledHash.finish()
                assert(matches == self.matchesLines(0..<self.settledLines, prefix))
                return matches
            }
        }

        private func matchesLines<C: Collection>(_ lines: Range<Int>, _ bytes: C) -> Bool where C.Element == UInt8 {
            var rest = bytes[...]
            for index in lines {
                guard let line = session.lineText(index), let ending = session.lineEnding(index),
                      rest.starts(with: line.utf8) else { return false }
                rest = rest.dropFirst(line.utf8.count)
                guard rest.starts(with: ending.asStr.utf8) else { return false }
                rest = rest.dropFirst(ending.lenBytes)
            }
            return rest.isEmpty
        }

        private func clearSettled() {
            highlights.removeAll(keepingCapacity: true)
            settledLines = 0
            settledBytes = 0
            settled = 0
            capped = false
            settledHash = SettledPrefixHash()
            head.removeAll(keepingCapacity: true)
            tail.removeAll(keepingCapacity: true)
            themed?.clear()
        }

        func reset(_ code: String) {
            commit = commitGeneration()
            idleTrims = 0
            session.reset(code)
            clearSettled()
            flushAndCollect(code)
            shrinkBuffers()
            if lineScratch.capacity > 4096 { lineScratch = [] }
        }

        func updateContinuing(_ code: String) {
            commit = commitGeneration()
            idleTrims = 0
            let tail = code.utf8.dropFirst(settledBytes)
            if capped || matchesLines(settledLines..<session.lineCount, tail) {
                return
            }
            let last = max(0, session.lineCount - 1)
            let end = session.lineText(last)?.utf8.count ?? 0
            let edit = SessionEdit.fromLineBytes(
                LineBytePos(settledLines, 0), LineBytePos(last, end), String(decoding: tail, as: UTF8.self)
            )
            do {
                let report = try session.applyEdit(edit)
                if let first = report.nextPendingLine, first < settledLines {
                    clearSettled()
                } else {
                    highlights.removeLast(highlights.count - settled)
                    themed?.truncate(settled)
                }
            } catch {
                session.reset(code)
                clearSettled()
            }
            flushAndCollect(code)
        }

        private func flushAndCollect(_ code: String) {
            session.flush()
            if session.isFaulted {
                clearSettled()
                return
            }
            let bytes = code.utf8
            let prior = settledBytes
            let target = bytes.lastIndex(of: 0x0A).map { bytes.distance(from: bytes.startIndex, to: $0) + 1 } ?? 0
            let count = session.lineCount
            var line = settledLines
            var offset = settledBytes
            while line < count, offset < bytes.count {
                let advancing = offset < target
                let more = pushLine(line, offset: offset, trackCap: advancing)
                offset += (session.lineText(line)?.utf8.count ?? 0) + (session.lineEnding(line)?.lenBytes ?? 0)
                line += 1
                if advancing {
                    settledLines = line
                    settledBytes = offset
                    settled = highlights.count
                }
                if !more { break }
            }
            if settledBytes > prior {
                var text = code
                text.withUTF8 { bytes in
                    let prefix = bytes.prefix(settledBytes)
                    settledHash.update(UnsafeBufferPointer(rebasing: prefix.dropFirst(prior)))
                    if head.count < 64 { head = Array(prefix.prefix(64)) }
                    tail = Array(prefix.suffix(64))
                }
            }
        }

        private func pushLine(_ line: Int, offset: Int, trackCap: Bool) -> Bool {
            guard let status = session.lineHighlightsInto(line, &lineScratch) else { return false }
            guard status == .ready, !lineScratch.isEmpty else { return true }
            let used = lineScratch.count
            Syntax.noteMapped(used)
            defer {
                if lineScratch.capacity > 4096 && used * 4 < lineScratch.capacity {
                    lineScratch = []
                    lineScratch.reserveCapacity(max(4096, used * 2))
                }
            }
            for item in lineScratch {
                if highlights.count == Syntax.maxTokens {
                    if trackCap { capped = true }
                    return false
                }
                let range = (item.range.lowerBound + offset)..<(item.range.upperBound + offset)
                highlights.append(SyntaxHighlight(range: range, paint: item.paint))
            }
            return true
        }

        func certifiedSpans(theme: SyntaxTheme, offset: Int) -> CertifiedSpans {
            let slot: Themed
            if let themed, !themed.compact, themed.theme == theme && themed.offset == offset {
                slot = themed
                if slot.spans.count > highlights.count { slot.spans.clear() }
            } else {
                slot = Themed(theme, offset: offset, count: highlights.count)
                themed = slot
            }
            let from = slot.spans.count
            if from < highlights.count {
                theme.appendCertifiedSpans(highlights.dropFirst(from), offset: offset, into: &slot.spans)
            }
            if slot.spans.capacity > 4096 && slot.spans.count * 4 < slot.spans.capacity {
                slot.spans.shrinkTo(max(4096, slot.spans.count * 2))
            }
            return slot.spans
        }

        func colorSpans(theme: SyntaxTheme, offset: Int) -> [ColorSpan] {
            let slot: Themed
            if let themed, themed.compact, themed.theme == theme, themed.offset == offset {
                slot = themed
                if slot.colors.count > highlights.count { slot.clear() }
            } else {
                slot = Themed(theme, offset: offset, count: highlights.count, compact: true)
                themed = slot
            }
            let from = slot.colors.count
            if from < highlights.count {
                theme.appendColorSpans(highlights.dropFirst(from), offset: offset, into: &slot.colors)
            }
            slot.shrink(to: 4096)
            return slot.colors
        }

        private func shrinkBuffers() {
            let target = max(64, 2 * highlights.count)
            if highlights.capacity > target * 2 {
                var trimmed: [SyntaxHighlight] = []
                trimmed.reserveCapacity(target)
                trimmed.append(contentsOf: highlights)
                highlights = trimmed
            }
            themed?.shrink(to: 64)
        }

        func freezeIfReady() { session.freezeIfReady() }

        func trimScratch(resting: Bool) {
            session.shrinkScratch()
            lineScratch = []
            if resting { themed = nil }
            shrinkBuffers()
        }
    }

    internal static var lexerState: LexerState {
        ensureRestHookRegistered()
        return runeExecutionLocal(forKey: "rune.kit.syntaxLexer", create: LexerState.init)
    }

    /// The cache belongs to the current execution context. Streams are ordered from
    /// least to most recently used. The session charges its own storage separately.
    internal final class LexerState: @unchecked Sendable {
        private let whole = Highlighter()
        private var webGeneration = RuneHighlights.webModuleGeneration()

        private func syncWebGeneration() {
            let generation = RuneHighlights.webModuleGeneration()
            if generation != webGeneration {
                webGeneration = generation
                resetAll()
            }
        }

        private(set) var lastProvisional = false

        private func checkedTokens(language: Language, code: String) -> [HighlightSpan] {
            let result = whole.highlightChecked(code, language: language)
            lastProvisional = result.provisional
            return result.tokens
        }

        func lexUncached(language: Language, code: String) -> [HighlightSpan] {
            syncWebGeneration()
            let tokens = checkedTokens(language: language, code: code)
            syncLease()
            return tokens
        }
        private let lease = MemoryLease.empty(gauge: Syntax.memoryGauge)
        private(set) var streams: [CachedStream] = []
        private(set) var last: [(Language, String)] = []
        private var singleLine: (Language, String, [SyntaxHighlight])?

        var streamBytes: Int { streams.reduce(0) { $0 + $1.bytes } }
        var gaugeBytes: Int { Int(lease.bytes) }
        var singleLineBytes: Int {
            guard let singleLine else { return 0 }
            return singleLine.1.utf8.count + singleLine.2.capacity * MemoryLayout<SyntaxHighlight>.stride
        }

        private func syncLease() {
            let sources = last.reduce(0) { $0 + $1.1.utf8.count }
            let extra = streams.reduce(0) { $0 + $1.extraBytes }
            lease.set(Int64(whole.heapBytes + singleLineBytes + sources + extra))
        }

        func resetAll() {
            lastProvisional = false
            streams = []
            last = []
            singleLine = nil
            whole.shrinkIdle()
            syncLease()
        }

        private func promote(_ index: Int) -> CachedStream {
            let stream = streams[index]
            stream.idleTrims = 0
            if index + 1 < streams.count { streams.append(streams.remove(at: index)) }
            return stream
        }

        private func continuing(_ language: Language, _ code: String) -> CachedStream? {
            var best: Int?
            var length = 0
            for (i, stream) in streams.enumerated()
            where stream.language == language && stream.settledBytes >= length && stream.continues(code) {
                best = i
                length = stream.settledBytes
            }
            guard let best else { return nil }
            let stream = promote(best)
            stream.updateContinuing(code)
            return stream
        }

        private func longestPrefix(_ language: Language, _ code: String, strict: Bool) -> Int? {
            var best: Int?
            var length = 0
            for (i, (lang, prior)) in last.enumerated() where lang == language {
                let size = prior.utf8.count
                if size >= length && (!strict || size < code.utf8.count) && code.utf8.starts(with: prior.utf8) {
                    best = i
                    length = size
                }
            }
            return best
        }

        private func evictStale() {
            let now = commitGeneration()
            streams.removeAll { stream in
                stream.commit > 0 && now > stream.commit && now - stream.commit > 1024 && !isLiveCommit(stream.commit)
            }
        }

        private func evictStreams() {
            #if os(WASI) && RUNE_BROWSER_ASSETS
            // A dormant stream can shed its isolated guest and thaw on edit.
            for stream in streams.dropLast() { stream.freezeIfReady() }
            #endif
            if streamBytes > Syntax.streamCacheBytes / 2 { evictStale() }
            while streams.count > Syntax.maxStreams || (streams.count > 1 && streamBytes > Syntax.streamCacheBytes) {
                streams.removeFirst()
            }
            syncLease()
        }

        private func highlightWhole(_ language: Language, _ code: String) -> [SyntaxHighlight] {
            let tokens = checkedTokens(language: language, code: code)
            var out: [SyntaxHighlight] = []
            out.reserveCapacity(min(tokens.count, Syntax.maxTokens))
            var capped = false
            Syntax.pushHighlights(&out, capped: &capped, runs: tokens)
            return out
        }

        // The whole-file lexer includes a standalone CR in the preceding token.
        // The editor session treats it as a line break. Preserve the whole-file
        // byte ranges during the interval between receiving a CR and its LF.
        private func needsWholeLineEndings(_ code: String) -> Bool {
            let bytes = code.utf8
            var pos = bytes.startIndex
            while let cr = bytes[pos...].firstIndex(of: 13) {
                let next = bytes.index(after: cr)
                if next == bytes.endIndex || bytes[next] != 10 { return true }
                pos = bytes.index(after: next)
            }
            return false
        }

        func highlights(language: Language, code: String) -> [SyntaxHighlight] {
            syncWebGeneration()
            lastProvisional = false
            if needsWholeLineEndings(code) { return highlightLine(language, code) }
            if let stream = continuing(language, code) {
                evictStreams()
                return stream.highlights
            }
            if code.utf8.contains(0x0A), let index = longestPrefix(language, code, strict: true) {
                last.remove(at: index)
                let stream = CachedStream(language: language, code: code)
                streams.append(stream)
                evictStreams()
                return stream.highlights
            }
            let out = highlightWhole(language, code)
            guard !lastProvisional else { return out }
            if let index = longestPrefix(language, code, strict: false) {
                last.remove(at: index)
            } else if last.count >= Syntax.maxLast {
                last.removeFirst()
            }
            last.append((language, code))
            syncLease()
            return out
        }

        private func streaming(_ language: Language, _ code: String) -> CachedStream? {
            syncWebGeneration()
            lastProvisional = false
            guard !needsWholeLineEndings(code) else { return nil }
            if let stream = continuing(language, code) { return stream }
            guard code.utf8.contains(0x0A) else { return nil }
            last.removeAll { $0.0 == language && code.utf8.starts(with: $0.1.utf8) }
            if let prior = singleLine, prior.0 == language && code.utf8.starts(with: prior.1.utf8) {
                singleLine = nil
            }
            if let i = streams.firstIndex(where: { $0.language == language }),
               streams.count >= Syntax.maxStreams || streamBytes + streams[i].bytes > Syntax.streamCacheBytes {
                let stream = promote(i)
                stream.reset(code)
                return stream
            }
            let stream = CachedStream(language: language, code: code)
            streams.append(stream)
            return stream
        }

        private func highlightLine(_ language: Language, _ code: String) -> [SyntaxHighlight] {
            if let prior = singleLine, prior.0 == language && code.utf8.elementsEqual(prior.1.utf8) {
                return prior.2
            }
            let out = highlightWhole(language, code)
            if !lastProvisional { singleLine = (language, code, out) }
            syncLease()
            return out
        }

        func highlightsStreaming(language: Language, code: String) -> [SyntaxHighlight] {
            guard let stream = streaming(language, code) else { return highlightLine(language, code) }
            evictStreams()
            return stream.highlights
        }

        func certifiedSpansStreaming(
            language: Language, code: String, theme: SyntaxTheme, offset: Int
        ) -> CertifiedSpans {
            guard let stream = streaming(language, code) else {
                return theme.certifiedSpans(highlightLine(language, code), offset: offset)
            }
            let result = stream.certifiedSpans(theme: theme, offset: offset)
            evictStreams()
            return result
        }

        func colorSpansStreaming(
            language: Language, code: String, theme: SyntaxTheme, offset: Int
        ) -> [ColorSpan] {
            guard let stream = streaming(language, code) else {
                return theme.colorSpans(highlightLine(language, code), offset: offset)
            }
            let result = stream.colorSpans(theme: theme, offset: offset)
            evictStreams()
            return result
        }

        func trimUnused() {
            whole.shrinkIdle()
            evictStale()
            streams.removeAll { stream in
                guard !isLiveCommit(stream.commit) else { return false }
                stream.idleTrims += 1
                return stream.idleTrims >= 2
            }
            if streams.isEmpty { streams = [] }
            for stream in streams { stream.trimScratch(resting: false) }
            syncLease()
        }

        func rest() { resetAll() }
    }
}
