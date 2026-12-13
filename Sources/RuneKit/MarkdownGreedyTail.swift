import Rune

/// A streaming reply can be rebuilt several times after the network stream
/// ends. Keep the final paragraph's breaks stable for that document alone.
struct MarkdownGreedyTail {
    struct History {
        static let capacity = 128
        private(set) var entries: [(document: UInt64, paragraph: UInt64)] = []
        private var next = 0

        mutating func record(document: UInt64, paragraph: UInt64) {
            if let index = entries.firstIndex(where: { $0.document == document }) {
                entries[index].paragraph = paragraph
            } else if entries.count < Self.capacity {
                entries.append((document, paragraph))
            } else {
                entries[next] = (document, paragraph)
                next = (next + 1) % Self.capacity
            }
        }

        mutating func remove(document: UInt64) {
            guard let i = entries.firstIndex(where: { $0.document == document }) else { return }
            entries.swapAt(i, entries.count - 1)
            entries.removeLast()
            if next > entries.count { next = 0 }
        }

        func paragraph(for document: UInt64) -> UInt64? {
            entries.first { $0.document == document }?.paragraph
        }
    }

    /// Count unkeyed documents before cache lookup. A sibling satisfied
    /// from cache still occupies its place in the current row's ordering.
    private struct FenceDocuments {
        var pass: UInt64?
        var counts: [UInt64: UInt32] = [:]

        mutating func clear() {
            counts.removeAll(keepingCapacity: counts.capacity <= 32)
        }

        static func next() -> UInt64? {
            guard currentRuntimeId() != nil, let (pass, scope) = memoBuildScopePass() else { return nil }
            let slot = runtimeSlot(Self.init, rest: { value, _ in value.clear() })
            let ordinal = slot.withValue { docs in
                if docs.pass != pass {
                    docs.pass = pass
                    docs.clear()
                }
                let value = docs.counts[scope] ?? 0
                docs.counts[scope] = value == .max ? .max : value + 1
                return value
            }
            var hash = MarkdownPairHasher()
            hash.writeByte(4)
            hash.writeUInt64(scope)
            hash.writeUInt64(UInt64(ordinal))
            return hash.finish128().lo
        }
    }

    let fenceDocument: UInt64?
    private let document: UInt64?
    private let active: Bool
    private let settledParagraph: UInt64?

    var settled: Bool { settledParagraph != nil }

    /// A table renderer creates no top-level paragraphs or diagram fences.
    /// Do not advance their shared document ordinal when mounting a row.
    init() {
        document = nil
        fenceDocument = nil
        active = false
        settledParagraph = nil
    }

    init(_ config: Markdown) {
        let id = Self.documentIdentity(config)
        document = id
        fenceDocument = id ?? FenceDocuments.next()
        active = config.isStreaming
        if let id, !active, config.isJustified, config.revealLineCount == nil {
            settledParagraph = runtimeSlot(History.init).value.paragraph(for: id)
        } else {
            settledParagraph = nil
        }
    }

    private static func documentIdentity(_ config: Markdown) -> UInt64? {
        guard config.rootKey != nil || config.streamKey != nil || !config.callerBlockKeys.isEmpty,
              currentRuntimeId() != nil, let scope = memoBuildScope() else { return nil }
        var hash = MarkdownPairHasher()
        if let key = config.rootKey {
            hash.writeByte(1)
            hash.writeString(key)
            hash.writeUInt64(scope)
        } else if let stream = config.streamKey {
            hash.writeByte(2)
            hash.writeUInt64(stream.sourceID)
            hash.writeUInt64(stream.epoch)
        } else {
            hash.writeByte(3)
            hash.writeUInt64(scope)
            hash.writeInt(config.callerBlockKeys.count)
            for block in config.callerBlockKeys {
                hash.writeInt(block.offset)
                hash.writeString(block.key)
            }
        }
        hash.writeBool(config.dialect.autolink)
        hash.writeBool(config.dialect.autolinkCode)
        hash.writeBool(config.dialect.hardBreaks)
        hash.writeBool(config.dialect.htmlAsText)
        hash.writeBool(config.dialect.mathAllowSuffix)
        if let transform = config.inputTransform { hash.writeDigest(transform.id) }
        return hash.finish128().lo
    }

    func hashSettle(into hash: inout MarkdownPairHasher) {
        hash.writeBool(settled)
        if let document, let settledParagraph {
            hash.writeUInt64(document)
            hash.writeUInt64(settledParagraph)
        }
    }

    func clear() {
        guard let document, active || settled else { return }
        runtimeSlot(History.init).value.remove(document: document)
    }

    /// The byte span disambiguates equal text in sibling list items.
    func greedy(
        _ config: Markdown, topBlock: Int, blockKey: String, lists: Int,
        quoted: Bool, map: MarkdownSpanMap?, text: String
    ) -> Bool {
        guard config.isJustified, config.revealLineCount == nil else { return false }
        let growing = active && (config.inputTransform != nil
            || !Markdown.tailParagraphClosed(config.source, map: map, quoted: quoted))
        guard let document, growing || settled else {
            if active && !growing { clear() }
            return growing
        }
        var hash = MarkdownPairHasher()
        hash.writeUInt64(document)
        hash.writeInt(topBlock)
        hash.writeString(blockKey)
        hash.writeInt(lists)
        hash.writeBool(quoted)
        if let segments = map?.segments, !segments.isEmpty {
            hash.writeInt(segments.lazy.map { $0.src.lowerBound }.min()!)
            hash.writeInt(segments.lazy.map { $0.src.upperBound }.max()!)
        }
        hash.writeString(text)
        let paragraph = hash.finish128().lo
        if growing {
            runtimeSlot(History.init).value.record(document: document, paragraph: paragraph)
            return true
        }
        if paragraph == settledParagraph { return true }
        clear()
        return false
    }
}

extension Markdown {
    /// Sets the returned element's key and identifies the document while a
    /// justified streaming paragraph settles.
    public func key(_ key: String) -> Self {
        var copy = self
        copy.rootKey = key
        return copy
    }
}

extension MarkdownView {
    public func key(_ key: String) -> Self {
        var copy = self
        copy.config = config.key(key)
        return copy
    }
}
