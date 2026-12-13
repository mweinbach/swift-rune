import Foundation

/// A certificate for the same-offset, bit-identical part of two complete paints.
/// A generation names one immutable submission, including across runtime switches.
/// Editing a frame's public instance array discards the certificate.
public struct UploadPrefixProof: Sendable, Equatable {
    public let basePaint: UInt64
    public let baseStreamGen: UInt64
    public let baseLen: Int
    public let nextStreamGen: UInt64
    public let prefixLen: Int
    /// Same-offset tail only. A change in stream length invalidates this proof.
    public let suffixLen: Int
    /// Leading instances and interior spans may include complete, balanced isolation scopes.
    public let prefixHasLayers: Bool
    public let scaleBits: UInt32
    public let paintVPBits: SIMD2<UInt32>
    public let textEmitKey: UInt64
    public let proofComparedInstances: UInt64
    public let strictVerify: Bool
    /// Sorted, disjoint unchanged ranges between the optional prefix and suffix.
    public var cleanSpans = UploadCleanSpans.empty
}

internal enum UploadSerial {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var serial: UInt64 = 0

    static func next() -> UInt64 {
        lock.withLock {
            serial &+= 1
            if serial == 0 { serial = 1 }
            return serial
        }
    }
}

/// An ordinary frame may certify a prefix. A loop-only frame instead specifies
/// all writable indices relative to one particular, previously submitted stream.
/// Runtime painting can be consumed by inspection, CPU or GPU. Certify the
/// candidate at the first upload read only. Copies of a frame share one result
/// and the input arrays are released as soon as that result is available.
private final class UploadCertification: @unchecked Sendable {
    private let lock = NSLock()
    private var build: (@Sendable () -> UploadPrefixProof)?
    private var result: UploadPrefixProof?

    init(_ make: @escaping @Sendable () -> UploadPrefixProof) { build = make }
    var pending: Bool { lock.withLock { build != nil } }

    func resolve() -> UploadPrefixProof {
        lock.withLock {
            if let result { return result }
            let value = build!()
            build = nil
            result = value
            return value
        }
    }
}

internal struct InstanceStream: Sendable {
    var paint: UInt64
    var generation: UInt64
    var scaleBits: UInt32
    var viewportBits: SIMD2<UInt32>
    var textEmitKey: UInt64
    var glyphResets: UInt64
    private var computedProof: UploadPrefixProof?
    private var certification: UploadCertification?
    var proof: UploadPrefixProof? {
        get { computedProof ?? certification?.resolve() }
        set { computedProof = newValue; certification = nil }
    }
    var hasPendingCertification: Bool { certification?.pending == true }

    init(paint: UInt64, generation: UInt64, scaleBits: UInt32, viewportBits: SIMD2<UInt32>,
         textEmitKey: UInt64, glyphResets: UInt64, proof: UploadPrefixProof? = nil) {
        self.paint = paint
        self.generation = generation
        self.scaleBits = scaleBits
        self.viewportBits = viewportBits
        self.textEmitKey = textEmitKey
        self.glyphResets = glyphResets
        computedProof = proof
    }

    mutating func deferCertification(_ make: @escaping @Sendable () -> UploadPrefixProof) {
        computedProof = nil
        certification = UploadCertification(make)
    }
    var patchBase: UInt64?
    var patched: [UInt32] = []

    mutating func recordPatch(_ indices: [UInt32]) {
        patchBase = generation
        generation = UploadSerial.next()
        proof = nil
        patched = indices
    }
}

extension RenderFrame {
    public var uploadPrefixProof: UploadPrefixProof? { instanceStream?.proof }
}

internal enum InstanceBytes {
    static let stride = MemoryLayout<RenderInstance>.stride
    static let block = 64

    /// Compare storage, including signed zeros and NaN payloads, rather than Float values.
    @inline(__always)
    static func same(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer,
                     _ start: Int, _ count: Int = 1) -> Bool {
        guard count > 0 else { return true }
        let offset = start * stride
        return memcmp(a.baseAddress! + offset, b.baseAddress! + offset, count * stride) == 0
    }

    static func hasLayerOrEffect(_ instances: ArraySlice<RenderInstance>) -> Bool {
        instances.contains {
            let k = $0.params.y
            return k == KIND_LAYER || k == KIND_LAYER_END || k == KIND_EFFECT || k == KIND_BACKDROP_BLUR
        }
    }
}

/// Top-level isolate boundaries and the enclosing extent of all custom
/// draws. Layer effects have state outside the instance stream, so neither
/// certified segment can include even a nested custom marker.
internal struct UploadLayerLayout {
    var scopes: [ClosedRange<Int>] = []
    var firstCustom = Int.max
    var lastCustomEnd = 0

    init?(_ items: [RenderInstance]) {
        var depth = 0, start = 0
        var custom = false
        for (i, item) in items.enumerated() {
            let kind = item.params.y
            if kind == KIND_LAYER {
                if depth == 0 { start = i; custom = false }
                let tag = item.params.w
                if tag == layerShaderParam || tag == layerMaskParam || tag == layerDropShadowParam ||
                    tag == layerMotionBlurParam || tag == layerScrollFadeBlurParam { custom = true }
                depth += 1
            } else if kind == KIND_LAYER_END {
                guard depth > 0 else { return nil }
                depth -= 1
                if depth == 0 {
                    scopes.append(start...i)
                    if custom { firstCustom = min(firstCustom, start); lastCustomEnd = i + 1 }
                }
            } else if kind == KIND_BACKDROP_BLUR || kind == KIND_EFFECT { return nil }
        }
        if depth != 0 { return nil }
    }

    @inline(__always)
    static func split(_ offset: Int, crossing scopes: [ClosedRange<Int>]) -> ClosedRange<Int>? {
        let i = scopes.partitionPoint(before: offset)
        guard i < scopes.count, scopes[i].lowerBound < offset else { return nil }
        return scopes[i]
    }

    func prefixBoundary(_ offset: Int) -> Int {
        let value = min(offset, firstCustom)
        return Self.split(value, crossing: scopes)?.lowerBound ?? value
    }

    func suffixBoundary(_ offset: Int) -> Int {
        let value = max(offset, lastCustomEnd)
        return Self.split(value, crossing: scopes).map { $0.upperBound + 1 } ?? value
    }
}

private extension Array where Element == ClosedRange<Int> {
    func partitionPoint(before offset: Int) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = low + (high - low) / 2
            if self[middle].upperBound < offset { low = middle + 1 }
            else { high = middle }
        }
        return low
    }
}

internal struct UploadPrefixTracker {
    static let minimumRuntimeCount = 64
    static let minimumCleanSpanCount = 32
    private var previous: InstanceStream?
    private var instances: [RenderInstance] = []
    private var precedingPatch: Range<Int>?

    mutating func invalidate() {
        previous = nil
        precedingPatch = nil
        instances = []
    }

    /// Keep generation and content, never a link to the preceding proof.
    private mutating func remember(_ stream: InstanceStream, _ items: [RenderInstance]) {
        previous = stream
        previous?.proof = nil
        previous?.patchBase = nil
        previous?.patched = []
        instances = items
    }

    /// Compare same-offset blocks between edits. Full runtime paints can carry
    /// custom Swift primitives, so a reused subtree alone cannot prove byte
    /// identity. The walk is bounded and never crosses a loop or custom fence.
    private static func interior(_ previous: [RenderInstance], _ items: [RenderInstance],
                                 old: UploadLayerLayout, new: UploadLayerLayout, start: Int, end: Int,
                                 limit: Int, floor: Int, compared: inout UInt64) -> UploadCleanSpans {
        var best = UploadCleanSpans()
        guard end - start >= minimumCleanSpanCount else { return best }
        previous.withUnsafeBytes { a in
            items.withUnsafeBytes { b in
                // A dirty gap can leave the stream inside a layer. Track openers
                // across gaps so a run inside an unchanged pointwise layer can
                // still certify its balanced children. Swift also accepts raw
                // instances, so compare each opener and child byte for byte.
                var oldLayers: [Int] = [], newLayers: [Int] = []
                var scanned = start
                func step(_ stack: inout [Int], _ kind: Float, at index: Int) {
                    if kind == KIND_LAYER { stack.append(index) }
                    if kind == KIND_LAYER_END { stack.removeLast() }
                }
                func matches() -> Bool {
                    guard oldLayers.count <= 64, oldLayers == newLayers else { return false }
                    for i in oldLayers {
                        let layer = items[i]
                        guard FrameDamage.layerInPlace(layer), layer.params.w != layerMaskParam else { return false }
                        compared &+= 1
                        guard InstanceBytes.same(a, b, i) else { return false }
                    }
                    return true
                }
                func record(_ rawStart: Int, _ rawEnd: Int) {
                    guard rawEnd - rawStart >= minimumCleanSpanCount else { return }
                    if old.scopes.isEmpty && new.scopes.isEmpty {
                        best.keepLargest(rawStart, rawEnd)
                        return
                    }
                    for i in scanned..<rawStart {
                        step(&oldLayers, previous[i].params.y, at: i)
                        step(&newLayers, items[i].params.y, at: i)
                    }
                    var lo = rawStart
                    var depth = oldLayers.count
                    for i in rawStart..<rawEnd {
                        let kind = items[i].params.y
                        // A closing marker with an opener outside the run
                        // cannot be certified. Keep the balanced part before it.
                        if kind == KIND_LAYER_END && oldLayers.count == depth {
                            if i - lo >= minimumCleanSpanCount && matches() { best.keepLargest(lo, i) }
                            lo = i + 1
                            depth -= 1
                        }
                        step(&oldLayers, kind, at: i)
                        step(&newLayers, kind, at: i)
                    }
                    scanned = rawEnd
                    // Likewise split before every unmatched opening marker.
                    // Check enclosing layers independently so an unsafe inner
                    // filter does not discard a clean range in its parent.
                    guard oldLayers.count == newLayers.count, depth <= 64 else { return }
                    for d in 0...min(oldLayers.count, 64) {
                        let end = d == oldLayers.count ? rawEnd : oldLayers[d]
                        if d >= depth {
                            best.keepLargest(lo, end)
                            lo = end + 1
                        }
                        if d == oldLayers.count { break }
                        let i = oldLayers[d]
                        guard i == newLayers[d], FrameDamage.layerInPlace(items[i]),
                              items[i].params.w != layerMaskParam else { break }
                        compared &+= 1
                        guard InstanceBytes.same(a, b, i) else { break }
                    }
                }
                var cursor = start, open = start, steps = 0
                while cursor < end && steps < 4096 {
                    steps += 1
                    if cursor >= limit && cursor < floor {
                        record(open, cursor)
                        cursor = min(end, floor)
                        open = cursor
                        continue
                    }
                    let cap = cursor < limit ? min(limit, end) : end
                    let length = min(InstanceBytes.block, cap - cursor)
                    if InstanceBytes.same(a, b, cursor, length) {
                        compared &+= UInt64(length)
                        cursor += length
                        continue
                    }
                    // Locate both boundaries exactly even if a dirty slot lies
                    // in the middle of an otherwise unchanged block.
                    let stop = cursor + length
                    while cursor < stop {
                        compared &+= 1
                        if !InstanceBytes.same(a, b, cursor) {
                            record(open, cursor)
                            open = cursor + 1
                        }
                        cursor += 1
                    }
                }
                record(open, cursor)
            }
        }
        return best
    }

    private static func certify(_ before: InstanceStream, previous: [RenderInstance],
                                current: InstanceStream, items: [RenderInstance],
                                prefixLimit: Int, suffixFloor: Int, strict: Bool,
                                balanced: Bool, trustedPatch: Bool) -> UploadPrefixProof {
        var prefix = 0, suffix = 0
        var compared: UInt64 = 0
        var layered = false
        var spans = UploadCleanSpans()
        func proof() -> UploadPrefixProof {
            let candidate = prefix > 0 || suffix > 0 || !spans.isEmpty
            return UploadPrefixProof(
                basePaint: candidate ? before.paint : 0, baseStreamGen: candidate ? before.generation : 0,
                baseLen: candidate ? previous.count : 0, nextStreamGen: current.generation,
                prefixLen: prefix, suffixLen: suffix, prefixHasLayers: layered,
                scaleBits: current.scaleBits, paintVPBits: current.viewportBits, textEmitKey: current.textEmitKey,
                proofComparedInstances: compared, strictVerify: strict, cleanSpans: spans)
        }
        guard let old = UploadLayerLayout(previous), let new = UploadLayerLayout(items),
              balanced || (old.scopes.isEmpty && new.scopes.isEmpty) else { return proof() }
        let limit = max(0, min(prefixLimit, previous.count, items.count, old.firstCustom, new.firstCustom))
        let floor = max(suffixFloor, old.lastCustomEnd, new.lastCustomEnd)
        previous.withUnsafeBytes { a in
            items.withUnsafeBytes { b in
                let identical = trustedPatch || a.baseAddress == b.baseAddress
                if identical { prefix = limit }
                while prefix < limit {
                    let count = min(InstanceBytes.block, limit - prefix)
                    if InstanceBytes.same(a, b, prefix, count) {
                        compared &+= UInt64(count)
                        prefix += count
                    } else {
                        let end = prefix + count
                        while prefix < end {
                            compared &+= 1
                            if !InstanceBytes.same(a, b, prefix) { break }
                            prefix += 1
                        }
                        break
                    }
                }
                guard balanced, previous.count == items.count else { return }
                let low = max(prefix, floor)
                var end = items.count
                if identical { end = min(low, items.count) }
                while end > low {
                    let count = min(InstanceBytes.block, end - low)
                    if InstanceBytes.same(a, b, end - count, count) {
                        compared &+= UInt64(count)
                        end -= count
                    } else {
                        let begin = end - count
                        while end > begin {
                            compared &+= 1
                            if !InstanceBytes.same(a, b, end - 1) { break }
                            end -= 1
                        }
                        break
                    }
                }
                suffix = items.count - end
            }
        }
        // A split inside either old or new isolation must move outside both.
        while true {
            let clipped = min(old.prefixBoundary(prefix), new.prefixBoundary(prefix))
            if clipped == prefix { break }
            prefix = clipped
        }
        while suffix > 0 {
            let start = items.count - suffix
            let clipped = max(old.suffixBoundary(start), new.suffixBoundary(start))
            if clipped == start { break }
            suffix = items.count - clipped
        }
        if balanced && !trustedPatch {
            spans = interior(previous, items, old: old, new: new, start: prefix,
                             end: min(items.count - suffix, previous.count), limit: limit, floor: floor,
                             compared: &compared)
        }
        layered = new.scopes.first.map { $0.lowerBound < prefix } ?? false
        for i in spans.indices where !layered {
            let span = spans[i]
            let pos = new.scopes.partitionPoint(before: Int(span.start))
            layered = pos < new.scopes.count && new.scopes[pos].lowerBound < span.end
        }
        return proof()
    }

    private static func empty(_ stream: InstanceStream, strict: Bool) -> UploadPrefixProof {
        UploadPrefixProof(basePaint: 0, baseStreamGen: 0, baseLen: 0, nextStreamGen: stream.generation,
                          prefixLen: 0, suffixLen: 0, prefixHasLayers: false,
                          scaleBits: stream.scaleBits, paintVPBits: stream.viewportBits,
                          textEmitKey: stream.textEmitKey, proofComparedInstances: 0, strictVerify: strict)
    }

    mutating func finish(_ frame: inout RenderFrame, paint: UInt64, scale: Float, viewport: SIMD2<Float>,
                         textEmitKey: UInt64, glyphResets: UInt64, eligible: Bool, strict: Bool,
                         prefixLimit: Int = .max, suffixFloor: Int = 0, retained: Bool = false) {
        let vp = SIMD2((viewport.x * scale).bitPattern, (viewport.y * scale).bitPattern)
        let stamp = InstanceStream(paint: paint, generation: UploadSerial.next(), scaleBits: scale.bitPattern,
                                   viewportBits: vp, textEmitKey: textEmitKey, glyphResets: glyphResets)
        var current = stamp
        let reusable = frame.elidedLayers.isEmpty && frame.materials.isEmpty &&
            !frame.marks.contains(where: { $0 != 0 }) && !frame.instances.isEmpty &&
            (!retained || frame.instances.count >= Self.minimumRuntimeCount)
        if eligible, reusable, let previous, previous.generation != 0, previous.scaleBits == scale.bitPattern,
           previous.viewportBits == vp, previous.textEmitKey == textEmitKey {
            let old = instances, new = frame.instances
            let limit = min(prefixLimit, precedingPatch?.lowerBound ?? .max)
            let floor = max(suffixFloor, precedingPatch?.upperBound ?? 0)
            current.deferCertification {
                Self.certify(previous, previous: old, current: stamp, items: new,
                             prefixLimit: limit, suffixFloor: floor, strict: strict,
                             balanced: retained, trustedPatch: false)
            }
        } else {
            current.proof = Self.empty(current, strict: strict)
        }
        frame.instanceStream = current
        precedingPatch = nil
        if reusable { remember(current, frame.instances) } else { invalidate() }
    }

    /// In-place loops explicitly enumerate all changed slots. Rebase the
    /// next ordinary paint onto this generation without retaining a second
    /// copy of the old instance buffer while the loop mutates it.
    mutating func finishPatch(_ frame: inout RenderFrame, base: InstanceStream?,
                              indices: [UInt32], strict: Bool) {
        guard var stream = base else { invalidate(); return }
        stream.recordPatch(indices)
        let stamp = stream
        let items = frame.instances
        let reusable = items.count >= Self.minimumRuntimeCount &&
            frame.elidedLayers.isEmpty && frame.materials.isEmpty && !frame.marks.contains(where: { $0 != 0 })
        if reusable, var prior = base, let first = indices.first, let last = indices.last,
           let start = Int(exactly: first), let end = Int(exactly: last), start <= end, end < items.count {
            prior.proof = nil
            let before = prior
            precedingPatch = start..<(end + 1)
            stream.deferCertification {
                Self.certify(before, previous: items, current: stamp, items: items, prefixLimit: start,
                             suffixFloor: end + 1, strict: strict, balanced: true, trustedPatch: true)
            }
        } else {
            precedingPatch = nil
            stream.proof = Self.empty(stream, strict: strict)
        }
        frame.instanceStream = stream
        if reusable { remember(stream, items) } else { invalidate() }
    }
}

/// The facts that must continue to hold before skipping any upload comparison.
/// Revisions are compared per page. A new runtime can supply different texels
/// under a locally identical generation number.
internal struct UploadEnvironment: Equatable {
    var deviceKey: UInt64
    var bufferGen: UInt64
    var bufferSize: Int
    var bufferCapacity: Int { bufferSize / InstanceBytes.stride }
    var viewport: SIMD2<Int>
    var srgb: Bool
    var fade: SIMD2<UInt32>
    var targetFormat: UInt64
    var hasSurfaces: Bool
    var surfaceFences: [UInt32]
    var hasCustomDraws: Bool
    var firstCustom = Int.max
    var lastCustomEnd = 0
    var glyphEpoch: UInt64
    var glyphResets: UInt64
    var glyphPageCount: Int
    var glyphRevisions: [UInt64]
    var glyphOverwriteEpochs: [UInt64]
    var glyphBindings: [GlyphTextureRows.Page]
    var lcd: Bool
    var subpixel: RenderSubpixelGeometry
    var imageEpoch: UInt64
    var imagePageCount: Int
    var imageRevisions: [UInt64]

    init(_ frame: RenderFrame, device: UInt64, bufferGen: UInt64, bufferSize: Int,
         viewport: SIMD2<Int>? = nil, targetFormat: UInt64 = 0, lcd: Bool? = nil,
         glyphTextureRows: GlyphTextureRows? = nil) {
        deviceKey = device
        self.bufferGen = bufferGen
        self.bufferSize = bufferSize
        self.viewport = viewport ?? SIMD2(frame.width, frame.height)
        srgb = frame.srgbBlend
        fade = SIMD2(frame.fadeStops.x.bitPattern, frame.fadeStops.y.bitPattern)
        self.targetFormat = targetFormat
        hasSurfaces = !frame.surfaces.isEmpty
        surfaceFences = frame.surfaces.map(\.beforeInstance)
        hasCustomDraws = !frame.materials.isEmpty || !frame.elidedLayers.isEmpty
        var first = Int.max, last = 0
        func note(_ index: UInt32) {
            first = min(first, Int(clamping: index))
            last = max(last, Int(clamping: UInt64(index) + 1))
        }
        for draw in frame.elementShaders { note(draw.layerInstance) }
        for draw in frame.filters.layerMasks { note(draw.layerInstance) }
        for draw in frame.filters.layerDropShadows { note(draw.layerInstance) }
        for draw in frame.filters.layerMotionBlurs { note(draw.layerInstance) }
        for draw in frame.filters.layerScrollFadeBlurs { note(draw.layerInstance) }
        firstCustom = first
        lastCustomEnd = last
        glyphResets = frame.instanceStream?.glyphResets ?? 0
        glyphPageCount = max(1, frame.baseGlyphPages.count)
        glyphBindings = glyphTextureRows?.pages ?? []
        if let clock = frame.glyphGlobalClock,
           frame.glyphPageEpochs.count == glyphPageCount,
           frame.glyphOverwriteEpochs.count == glyphPageCount {
            // Appending into an unused shelf changes texture bytes but leaves
            // every previously emitted instance and UV valid.
            glyphEpoch = clock
            glyphRevisions = frame.glyphPageEpochs
            glyphOverwriteEpochs = frame.glyphOverwriteEpochs
        } else {
            glyphEpoch = frame.glyphGeneration
            glyphRevisions = frame.glyphPageRevisions
            glyphOverwriteEpochs = []
        }
        self.lcd = lcd ?? frame.requestsLCD
        subpixel = frame.subpixelGeometry
        imageEpoch = frame.imageRevision
        imagePageCount = max(1, frame.imagePages.count)
        imageRevisions = frame.imagePageRevisions
    }

    func matchesGlyphBindings(_ current: UploadEnvironment) -> Bool {
        guard glyphBindings.count == current.glyphBindings.count else { return false }
        for i in glyphBindings.indices {
            let a = glyphBindings[i], b = current.glyphBindings[i]
            if a.width != b.width || a.height != b.height { return false }
        }
        return true
    }

    func matchesBuffer(_ current: UploadEnvironment) -> Bool {
        deviceKey == current.deviceKey && bufferGen == current.bufferGen && bufferSize == current.bufferSize
    }
}
