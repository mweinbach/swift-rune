import Foundation
import RunePerf
#if canImport(Dispatch)
import Dispatch
#endif

/// ARC identity distinguishes two offers even when their bytes are
/// identical. A window that is finishing a write may retire only its own
/// launch snapshot. Other windows release stale references when they trim.
internal final class OfferedMasks: Sendable {
    let cache: MaskCache
    let lease: MemoryLease

    init(_ cache: MaskCache) {
        self.cache = cache
        self.lease = TextMemory.caches.track(Int64(cache.retainedBytes))
    }
}

internal final class OfferedMaskSlot: @unchecked Sendable {
    static let shared = OfferedMaskSlot()
    private let lock = NSLock()
    private var snapshot: OfferedMasks?

    func set(_ cache: MaskCache) {
        let next = cache.isEmpty ? nil : OfferedMasks(cache)
        lock.withLock { snapshot = next }
    }

    func get() -> OfferedMasks? { lock.withLock { snapshot } }

    func clear(ifSame consumed: OfferedMasks) {
        lock.withLock {
            if snapshot === consumed { snapshot = nil }
        }
    }
}

internal struct MaskSession {
    var offered: OfferedMasks?
    var saving = MaskCacheSaving.unstarted
    var hits: UInt64 = 0
    var colorPlaced: UInt64 = 0

    mutating func trim(
        slot: OfferedMaskSlot, idle: Bool, writable: Bool, now: TimeInterval
    ) {
        _ = saving.step(.settle(now: now))
        guard let snapshot = offered else { return }
        if case .written = saving {
            slot.clear(ifSame: snapshot)
            offered = nil
        } else if idle && !writable {
            slot.clear(ifSame: snapshot)
            offered = nil
        } else if slot.get() !== snapshot {
            offered = nil
        }
    }

    mutating func read(
        _ key: MaskCache.StableKey, width: Int, height: Int
    ) -> [UInt8]? {
        guard let cache = offered?.cache,
              let entry = cache.lookup(key),
              entry.width == width, entry.height == height,
              entry.color == key.color, let bytes = cache.bytes(for: entry)
        else { return nil }
        hits &+= 1
        return Array(bytes)
    }

    /// Use a detached, immutable snapshot so callbacks may reenter the
    /// engine and so background work never pins a window or a live atlas.
    struct Write: Sendable {
        let stamp: UInt64
        let snapshot: MaskSnapshot
        let earlier: OfferedMasks?
        let sink: @Sendable ([UInt8]) -> Void
        let done = MaskCacheAtomicFlag(false)

        func start() {
            #if canImport(Dispatch) && !os(WASI)
            DispatchQueue.global(qos: .utility).async { encode() }
            #else
            encode()
            #endif
        }

        private func encode() {
            sink(MaskCache.encode(stamp: stamp, items: snapshot.entries(), earlier: earlier?.cache))
            done.store(true)
        }
    }
}

extension TextSystem {
    /// A painted frame arms the first save. Idle timer polls can finish it
    /// without requiring a second paint or mutating application state.
    @discardableResult
    public func maskCacheFrame(_ frame: Bool) -> TimeInterval? {
        #if os(Windows)
        return glyphAtlas.maskCacheFrame(
            frame, now: ProcessInfo.processInfo.systemUptime,
            slot: .shared, stamp: MaskCache.buildStamp(), sink: MaskCache.currentSink()
        )
        #else
        // Without a PE stamp an offered cache cannot be verified.
        return nil
        #endif
    }
}

#if canImport(CRuneDesktopText) && !canImport(CoreText)
/// The desktop shaper packs coverage into tiles, some spanning multiple
/// clusters. Persist individual glyphs only. A tile's identity includes
/// native font bytes and exact placement, ink and display metadata.
internal struct MaskFontRegistry {
    struct Face {
        let bytes: Data
        let hash: UInt64
        let index: UInt32
    }

    private(set) var faces: [DesktopFont: Face] = [:]

    mutating func retain(_ live: Set<DesktopFont>) {
        if faces.isEmpty { return }
        faces = faces.filter { live.contains($0.key) }
        ParagraphState.shrink(&faces, floor: 8)
    }

    private mutating func resolve(_ font: DesktopFont) -> Face? {
        if let cached = faces[font] { return cached }
        for candidate in FontFamily.candidates(in: font.family) {
            guard let reference = DefaultFontFaceCache.shared.resolve(candidate),
                  let data = SystemFontFiles.shared.load(reference.path),
                  !data.isEmpty else { continue }
            let face = Face(bytes: data, hash: GlyphAtlas.fontIdentityHash(data),
                            index: UInt32(clamping: reference.face))
            faces[font] = face
            return face
        }
        return nil
    }

    private struct Digest {
        var value: UInt64 = 0xcbf29ce484222325

        mutating func add(_ number: some FixedWidthInteger) {
            var little = number.littleEndian
            withUnsafeBytes(of: &little) { bytes in
                for byte in bytes { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
            }
        }

        mutating func add(_ string: String) {
            add(string.utf8.count)
            for byte in string.utf8 { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        }
    }

    mutating func key(
        _ key: DesktopMaskKey, width: Int, height: Int, color: Bool
    ) -> MaskCache.StableKey? {
        guard color || key.outlineMode != nil,
              !key.text.source.isEmpty, key.text.source.utf8.count <= 64,
              key.text.source.count == 1, let face = resolve(key.font)
        else { return nil }
        let font = key.font
        var digest = Digest()
        digest.add(font.family)
        digest.add(font.features)
        digest.add(font.variations)
        digest.add(font.language)
        digest.add(font.weight)
        digest.add(font.mono ? 1 : 0)
        digest.add(font.direction)
        digest.add(font.settingsEpoch)
        #if os(Windows)
        digest.add(font.chromiumMask ? 1 : 0)
        digest.add(font.clearType ? 1 : 0)
        digest.add(font.pixelGeometry)
        digest.add(font.textGamma.bitPattern)
        digest.add(font.enhancedContrast.bitPattern)
        #endif
        digest.add(key.text.source)
        digest.add(width)
        digest.add(height)
        digest.add(key.x)
        digest.add(key.y)
        digest.add(key.phase.x)
        digest.add(key.phase.y)
        digest.add(key.sourceColumns?.lowerBound ?? Int.min)
        digest.add(key.sourceColumns?.upperBound ?? Int.min)
        digest.add(key.inkOwner?.lowerBound ?? Int32.min)
        digest.add(key.inkOwner?.upperBound ?? Int32.min)
        digest.add(key.outlineMode?.rawValue ?? "")
        digest.add(key.outlineResidualX)
        #if os(Linux)
        if let pipeline = key.classicPipeline {
            digest.add(pipeline.dilate ? 1 : 0)
            digest.add(pipeline.flatten ? 1 : 0)
            digest.add(pipeline.hint ? 1 : 0)
            digest.add(key.classicGlideX)
        }
        #endif
        digest.add(key.inkBucket)
        digest.add(key.subpixelMode)
        digest.add(key.lcdFilterMode)
        digest.add(key.geometryHash)
        return MaskCache.StableKey(
            font: face.hash, index: face.index, glyph: UInt32(truncatingIfNeeded: digest.value >> 32) & MaskCache.StableKey.glyphMask,
            size: font.sizePx.bitPattern, coords: digest.value,
            skew: font.italic ? 1 : 0, color: color,
            displayProfileBits: key.displayProfileBits
        )
    }
}
#endif
