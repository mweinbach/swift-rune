import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Android)
import Android
#endif

/// Immutable value behind an element's single style pointer. This lets
/// labels with the same typography share storage even across view builds.
/// Empty elements and unmodified body labels use a nil pointer.
internal struct TextStyleRef: Sendable {
    private final class Box: Sendable {
        let value: TextStyle
        init(_ value: TextStyle) { self.value = value }
    }

    private let box: Box?

    internal init() { box = nil }

    internal init(_ style: TextStyle) {
        if Self.exact(style, .body) {
            box = nil
        } else if style.paragraphBlocks.isEmpty && style.inlineBoxSpacers.isEmpty &&
                  style.spanBoxSpacers.isEmpty && style._ext.isDefault {
            box = Pool.current.intern(style)
        } else {
            // Layout-specific bytes and per-span payloads are usually
            // unique. Keep the nested value's own COW semantics.
            box = Box(style)
        }
    }

    internal var value: TextStyle {
        box?.value ?? .body
    }

    internal func sharesStorage(with other: Self) -> Bool { box === other.box }
    internal var identity: ObjectIdentifier? { box.map(ObjectIdentifier.init) }

    internal var heapBytes: Int {
        guard let box else { return 0 }
        let owners = max(1, Int(_getRetainCount(box)) - 2)
        let spans = box.value.spanStyles
        var bytes = 2 * MemoryLayout<UInt>.size + MemoryLayout<TextStyle>.stride
        bytes += spans.capacity * MemoryLayout<SpanStyle>.stride
        for span in spans { bytes += span.heapBytes }
        return bytes / owners
    }

    /// Swift style equality intentionally compares resolved, rather than
    /// authored, wrapping and alignment. An intern must also preserve which
    /// options the caller supplied and the original floating-point values.
    private static func exact(_ a: borrowing TextStyle, _ b: borrowing TextStyle) -> Bool {
        guard a.size.bitPattern == b.size.bitPattern,
              a.weight.bitPattern == b.weight.bitPattern,
              a.lineHeight?.bitPattern == b.lineHeight?.bitPattern,
              a.letterSpacing.bitPattern == b.letterSpacing.bitPattern,
              a.textIndent.bitPattern == b.textIndent.bitPattern,
              a.placeholderIndent.bitPattern == b.placeholderIndent.bitPattern,
              a.suppliesAlignment == b.suppliesAlignment,
              a.suppliesWrap == b.suppliesWrap,
              a == b else { return false }
        if case .fixed(let lhs) = a.opticalSize, case .fixed(let rhs) = b.opticalSize,
           lhs.bitPattern != rhs.bitPattern { return false }
        if !a.variations.isEmpty && !TextUTF8Key.equalBytes(a.variations, b.variations) { return false }
        if !a.features.isEmpty && !TextUTF8Key.equalBytes(a.features, b.features) { return false }
        return true
    }

    /// A small integer mixer distributes the high bits of common sizes
    /// and weights. A hit always requires an exact comparison.
    internal static func slot(for style: borrowing TextStyle) -> Int {
        var h = style.size.bitPattern &* 0x9e3779b1
        h = (h ^ style.weight.bitPattern) &* 0x85ebca6b
        h = (h ^ (style.lineHeight?.bitPattern ?? 0)) &* 0xc2b2ae35
        h = (h ^ style.letterSpacing.bitPattern) &* 0x9e3779b1
        h ^= h >> 16
        h ^= style.italic ? 0x12 : 0
        h ^= style.suppliesWrap ? 0x28 : 0
        h ^= style.suppliesAlignment ? 0x04 : 0
        switch style.family {
        case .systemUI: break
        case .monospace: h ^= 0x16
        case .systemMono: h ^= 0x45
        case .custom(let name): h ^= UInt32(truncatingIfNeeded: name.utf8.count) &* 0x85ebca6b
        }
        return Int(h & 127)
    }

    private final class Pool {
        private struct Entry { weak var ref: Box? }
        private var slots = [Entry](repeating: Entry(), count: 128)

        #if !os(Windows) && !os(WASI)
        private static let key: pthread_key_t? = {
            var key = pthread_key_t()
            let status = pthread_key_create(&key) { raw in
                if let raw { Unmanaged<Pool>.fromOpaque(raw).release() }
            }
            return status == 0 ? key : nil
        }()
        #endif

        static var current: Pool {
            #if !os(Windows) && !os(WASI)
            if let key {
                if let raw = pthread_getspecific(key) {
                    return Unmanaged<Pool>.fromOpaque(raw).takeUnretainedValue()
                }
                let pool = Pool()
                let owned = Unmanaged.passRetained(pool)
                if pthread_setspecific(key, owned.toOpaque()) == 0 { return pool }
                owned.release()
            }
            #endif
            let slot = "rune.text.style.pool"
            let local = RuneExecutionContext.locals
            if let cache = local[slot] as? Pool { return cache }
            let pool = Pool()
            local[slot] = pool
            return pool
        }

        func intern(_ style: TextStyle) -> Box {
            let start = TextStyleRef.slot(for: style)
            var vacant: Int?
            for probe in 0..<4 {
                let index = (start + probe) & 127
                if let existing = slots[index].ref {
                    if TextStyleRef.exact(style, existing.value) { return existing }
                } else if vacant == nil {
                    vacant = index
                }
            }
            let result = Box(style)
            slots[vacant ?? start].ref = result
            return result
        }
    }
}
