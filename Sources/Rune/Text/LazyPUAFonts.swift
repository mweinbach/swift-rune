// Private Use Area fallback faces from rune-text/src/fonts/lazy_pua.rs.
import Foundation
#if os(Windows) || os(Linux)
import Synchronization
#endif

func isPUA(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0xe000...0xf8ff, 0xf0000...0xffffd, 0x100000...0x10fffd: return true
    default: return false
    }
}

func containsPUA(_ text: String) -> Bool {
    text.unicodeScalars.contains(where: isPUA)
}

func puaRanges(_ text: String) -> [Range<Int>] {
    var ranges: [Range<Int>] = []
    var offset = 0
    for scalar in text.unicodeScalars {
        let end = offset + scalar.utf8.count
        if isPUA(scalar) {
            if let last = ranges.last, last.upperBound == offset {
                ranges[ranges.count - 1] = last.lowerBound..<end
            } else { ranges.append(offset..<end) }
        }
        offset = end
    }
    return ranges
}

/// User font lists and explicit span faces keep precedence over private
/// fallback fonts. The web host's final platform catch-all stays last.
func appendPUA(_ base: [String], _ pua: [String]) -> [String] {
    guard !pua.isEmpty else { return base }
    var end = base.count
    while end > 0 && base[end - 1].lowercased() == "rune platform" { end -= 1 }
    var result = Array(base.prefix(end))
    for name in pua where !result.contains(where: { $0.lowercased() == name.lowercased() }) {
        result.append(name)
    }
    result.append(contentsOf: base[end...])
    return result
}

/// Separate pending and materializing batches. Registrations that arrive
/// while a decoder runs remain pending until the next PUA observation.
final class LazyPUAFonts: @unchecked Sendable {
    static let shared = LazyPUAFonts()
    private let lock = NSLock()
    private var seen = Set<Data>()
    private var pending = [Data]()
    private var busy = false
    private var families = [String]()
    private var generation: UInt64 = 0

    var epoch: UInt64 { lock.withLock { generation } }
    #if os(Windows) || os(Linux)
    private let waiting = Atomic(false)
    var hasPending: Bool { waiting.load(ordering: .acquiring) }
    #else
    var hasPending: Bool { lock.withLock { !pending.isEmpty } }
    #endif
    var materializedFamilies: [String] { lock.withLock { families } }

    @discardableResult
    func register(_ fonts: [Data]) -> Bool {
        lock.withLock {
            let count = pending.count
            for font in fonts where !font.isEmpty && font.count <= MAX_WOFF2_DECOMPRESSED_BYTES {
                if seen.insert(font).inserted { pending.append(font) }
            }
            guard pending.count > count else { return false }
            generation &+= 1
            #if os(Windows) || os(Linux)
            waiting.store(true, ordering: .releasing)
            #endif
            return true
        }
    }

    func materialize(using load: (Data) -> [String]) {
        let batch: [Data] = lock.withLock {
            guard !busy, !pending.isEmpty else { return [] }
            busy = true
            #if os(Windows) || os(Linux)
            waiting.store(false, ordering: .releasing)
            #endif
            defer { pending.removeAll() }
            return pending
        }
        guard !batch.isEmpty else { return }
        let added = batch.flatMap(load)
        lock.withLock {
            for name in added where !families.contains(name) { families.append(name) }
            busy = false
        }
    }
}

/// Delays decompression, name-table extraction, and native registration
/// until a text leaf contains a private-use scalar.
public func registerLazyPUAFonts(_ fonts: [Data]) {
    if LazyPUAFonts.shared.register(fonts) { FontFamiliesRegistry.bumpEpoch() }
}

extension App {
    /// Register a batch at startup. Font data is decoded only when a text
    /// leaf first uses a scalar in a Unicode private-use area.
    public func lazyPUAFonts(_ fonts: [Data]) -> Self {
        guard !fonts.isEmpty else { return self }
        var copy = self
        copy.lazyPUAFontBatches.append(fonts)
        return copy
    }

    public func lazyPuaFonts(_ fonts: [Data]) -> Self { lazyPUAFonts(fonts) }
}
