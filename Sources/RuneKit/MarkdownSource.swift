import Foundation
import Rune

/// An assertion that the first len bytes of a Markdown stream are unchanged
/// for this source and epoch. Bump the epoch after edits or truncation.
public struct StreamSourceKey: Sendable, Hashable {
    public let sourceID: UInt64
    public let epoch: UInt64
    public let len: Int

    public init(sourceID: UInt64, epoch: UInt64, len: Int) {
        self.sourceID = sourceID
        self.epoch = epoch
        self.len = len
    }

    public func withLen(_ length: Int) -> Self { .init(sourceID: sourceID, epoch: epoch, len: length) }
}

/// Source ownership labels mirror the Markdown APIs. Swift strings share
/// immutable backing storage through copy-on-write in all three cases.
public enum MarkdownSource: Sendable {
    case owned(String)
    case shared(String)
    case local(String)

    public init(_ source: String = "") { self = .owned(source) }
    public func asStr() -> String {
        switch self {
        case let .owned(text), let .shared(text), let .local(text): text
        }
    }
    public var len: Int { asStr().utf8.count }
    public var isEmpty: Bool { asStr().isEmpty }
}

/// An append-only conversation, log, or other live Markdown document.
/// Use a distinct source ID for each independently changing document.
public struct AppendableSource: Sendable {
    public let sourceID: UInt64
    public private(set) var epoch: UInt64 = 1
    private var buffer: String

    public init(sourceID: UInt64, initial: String = "") {
        self.sourceID = sourceID
        buffer = initial
    }

    public mutating func append(_ text: String) { buffer.append(text) }

    public mutating func replace(_ text: String) {
        buffer = text
        epoch &+= 1
    }

    /// Round down to a Unicode scalar boundary in the UTF-8 buffer.
    public mutating func truncate(_ newLength: Int) {
        guard newLength < len else { return }
        let bytes = buffer.utf8
        var cut = bytes.index(bytes.startIndex, offsetBy: max(0, newLength))
        while cut > bytes.startIndex && bytes[cut] & 0xC0 == 0x80 {
            bytes.formIndex(before: &cut)
        }
        buffer = String(decoding: bytes[..<cut], as: UTF8.self)
        epoch &+= 1
    }

    public mutating func clear() {
        guard !buffer.isEmpty else { return }
        buffer.removeAll(keepingCapacity: true)
        epoch &+= 1
    }

    public func asStr() -> String { buffer }
    public var len: Int { buffer.utf8.count }
    public var isEmpty: Bool { buffer.isEmpty }
    public func streamKey() -> StreamSourceKey { .init(sourceID: sourceID, epoch: epoch, len: len) }
    public func prefixKey(_ byteLength: Int) -> StreamSourceKey { streamKey().withLen(max(0, min(byteLength, len))) }
}

extension Markdown {
    public typealias Source = MarkdownSource

    public static func fromShared(_ source: String) -> Self { Self(source) }
    public static func fromSource(_ source: MarkdownSource) -> Self { Self(source.asStr()) }
    public static func borrowed() -> Self { Self("") }
    public static func forStream(_ key: StreamSourceKey) -> Self { borrowed().streaming().streamKey(key) }
    public static func forStream(_ source: AppendableSource) -> Self {
        Self(source.asStr()).streaming().streamKey(source.streamKey())
    }

    public func streamKey(_ key: StreamSourceKey?) -> Self {
        var copy = self
        copy.streamKey = key
        return copy
    }

    public func buildStr<State>(_ kit: Kit, _ source: String) -> El<State> {
        var copy = self
        copy.source = source
        return copy.build(kit)
    }

    public func renderStr<State>(_ style: MarkdownStyle, _ source: String) -> El<State> {
        var copy = self
        copy.source = source
        return copy.render(style)
    }
}

extension MarkdownView {
    public func streamKey(_ key: StreamSourceKey?) -> Self {
        var copy = self
        copy.config.streamKey = key
        return copy
    }

    public func buildStr(_ kit: Kit, _ source: String) -> El<State> {
        var copy = self
        copy.config.source = source
        return copy.build(kit)
    }

    public func renderStr(_ style: MarkdownStyle, _ source: String) -> El<State> {
        var copy = self
        copy.config.source = source
        return copy.render(style)
    }
}

/// A selectable stream can keep old copy closures alive while new messages
/// arrive. Append just the suffix to a separate backing so those closures
/// never force the author's source to copy on every append.
internal final class MarkdownEpochBacking: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8]

    init(_ source: String) { bytes = Array(source.utf8) }

    var heapBytes: Int { lock.withLock { bytes.capacity } }
    func trimSlack() { lock.withLock { MarkdownCacheBytes.trimSlack(&bytes) } }

    func append(_ source: String, from previous: Int) -> Bool {
        lock.withLock {
            guard previous == bytes.count, previous <= source.utf8.count else { return false }
            bytes.append(contentsOf: source.utf8.dropFirst(previous))
            return true
        }
    }

    func prefix(_ length: Int) -> String {
        lock.withLock { String(decoding: bytes.prefix(length), as: UTF8.self) }
    }
}

internal enum MarkdownCopySource: Sendable {
    case owned(String)
    case stream(MarkdownEpochBacking, Int)

    func text() -> String {
        switch self {
        case .owned(let value): value
        case let .stream(backing, end): backing.prefix(end)
        }
    }
}

internal enum MarkdownStreamResolution: Equatable {
    case invalidProof, miss, exact, append(Int), epochMismatch, shorterPrefix

    static func resolve(
        epoch: UInt64?, length: Int?, proof: StreamSourceKey, byteCount: Int
    ) -> Self {
        guard proof.len == byteCount else { return .invalidProof }
        guard let epoch, let length else { return .miss }
        guard epoch == proof.epoch else { return .epochMismatch }
        if byteCount == length { return .exact }
        return byteCount > length ? .append(length) : .shorterPrefix
    }
}
