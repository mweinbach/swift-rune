import Foundation
import RunePerf
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics

/// CTFont is immutable. Keeping the exact face preserves variations,
/// transforms and size-specific coordinates without retaining a shaped run.
private struct AppleOutlineSource: @unchecked Sendable {
    let font: CTFont
    let glyph: CGGlyph
    let upem: Float

}
#endif

/// Native glyph extraction already resolves variable coordinates and hinting.
/// Keep those paths independent of the originating text run so a deferred
/// mask never has to retain a platform layout or a graphics context.
struct NativeOutlinePath: Sendable {
    let commands: [OutlinePathCommand]
    let upem: Float

    #if canImport(CoreText) && canImport(CoreGraphics)
    fileprivate var apple: AppleOutlineSource?

    static func fromApple(font: CTFont, glyph: CGGlyph, upem: Float, commands: inout [OutlinePathCommand]) -> Self {
        OutlineBuilder.commands(font: font, glyph: glyph, into: &commands)
        var value = NativeOutlinePath(commands: commands, upem: upem)
        value.apple = AppleOutlineSource(font: font, glyph: glyph, upem: upem)
        return value
    }
    #endif

    init(commands: [OutlinePathCommand], upem: Float) {
        self.commands = commands
        self.upem = upem
    }

    func build() -> BuiltOutline? { OutlineBuilder.build(commands: commands, upem: upem) }
}

/// Desktop outline providers normally return coordinates on a 1/64 pixel
/// grid. Compact that common case losslessly and keep full precision for
/// other providers. No compiled band records are retained here.
private enum StoredOutlinePath: Sendable {
    case fixed([UInt8], [SIMD2<Int16>], Float)
    case exact(NativeOutlinePath)
    #if canImport(CoreText) && canImport(CoreGraphics)
    case apple(AppleOutlineSource)
    #endif

    init(_ source: NativeOutlinePath) {
        #if canImport(CoreText) && canImport(CoreGraphics)
        if let face = source.apple {
            self = .apple(face)
            return
        }
        #endif
        var kinds: [UInt8] = []
        var points: [SIMD2<Int16>] = []
        kinds.reserveCapacity(source.commands.count)
        points.reserveCapacity(source.commands.count * 2)
        // Native paths often contain negative zero after flipping the Y axis.
        // Preserve it exactly without expanding the whole glyph to doubles.
        func encode(_ value: Double) -> Int16? {
            if value == 0 && value.sign == .minus { return .min }
            guard let fixed = Int16(exactly: value * 64), fixed != .min else { return nil }
            return fixed
        }
        func emit(_ p: SIMD2<Double>) -> Bool {
            guard let x = encode(p.x), let y = encode(p.y) else { return false }
            points.append(SIMD2(x, y))
            return true
        }
        for command in source.commands {
            let fits: Bool
            switch command {
            case .moveTo(let p):
                kinds.append(0)
                fits = emit(p)
            case .lineTo(let p):
                kinds.append(1)
                fits = emit(p)
            case .quadTo(let a, let b):
                kinds.append(2)
                fits = emit(a) && emit(b)
            case .curveTo(let a, let b, let c):
                kinds.append(3)
                fits = emit(a) && emit(b) && emit(c)
            case .close:
                kinds.append(4)
                fits = true
            }
            if !fits {
                self = .exact(source)
                return
            }
        }
        self = .fixed(kinds, points, source.upem)
    }

    var bytes: Int {
        switch self {
        #if canImport(CoreText) && canImport(CoreGraphics)
        case .apple: 0
        #endif
        case .fixed(let kinds, let points, _):
            kinds.capacity + points.capacity * MemoryLayout<SIMD2<Int16>>.stride
        case .exact(let source):
            source.commands.capacity * MemoryLayout<OutlinePathCommand>.stride
        }
    }

    func rebuild() -> [SIMD4<UInt32>]? {
        OutlineExtractionScratch.borrow { commands, texels in
            let units: Float
            switch self {
            case .exact(let path):
                // Borrow the original glyph directly rather than duplicating
                // a path which could not use the compact representation.
                guard OutlineBuilder.buildInto(commands: path.commands, upem: path.upem, texels: &texels) != nil
                else { return nil }
                return texels
            #if canImport(CoreText) && canImport(CoreGraphics)
            case .apple(let source):
                OutlineBuilder.commands(font: source.font, glyph: source.glyph, into: &commands)
                units = source.upem
            #endif
            case .fixed(let kinds, let points, let upem):
                var i = 0
                func decode(_ value: Int16) -> Double { value == .min ? -0.0 : Double(value) / 64 }
                func next() -> SIMD2<Double> {
                    defer { i += 1 }
                    return SIMD2(decode(points[i].x), decode(points[i].y))
                }
                if commands.capacity < kinds.count { commands.reserveCapacity(kinds.count) }
                for kind in kinds {
                    switch kind {
                    case 0: commands.append(.moveTo(next()))
                    case 1: commands.append(.lineTo(next()))
                    case 2: commands.append(.quadTo(next(), next()))
                    case 3: commands.append(.curveTo(next(), next(), next()))
                    default: commands.append(.close)
                    }
                }
                units = upem
            }
            guard OutlineBuilder.buildInto(commands: commands, upem: units, texels: &texels) != nil
            else { return nil }
            return texels
        }
    }
}

/// Source metadata is append-only within a generation. A frame can therefore
/// keep a stable reference even as another thread paints or appends glyphs.
/// Full CPU reconstruction occurs only on demand, such as a software capture
/// or a texture migration to a renderer that never saw the earlier records.
final class OutlineSources: @unchecked Sendable {
    typealias Texel = SIMD4<UInt32>
    private enum Source: Sendable {
        case glyph(StoredOutlinePath)
        case hint([UInt32])
        case group([Texel])
        indirect case diagram(DiagramPathSpec, Float, PathBudget)

        var bytes: Int {
            switch self {
            case .glyph(let path): path.bytes
            case .hint(let bits): bits.capacity * MemoryLayout<UInt32>.stride
            case .group(let values): values.capacity * MemoryLayout<Texel>.stride
            case .diagram(let spec, _, _): spec.heapBytes + MemoryLayout<PathBudget>.stride
            }
        }

        func rebuild() -> (values: [Texel], relative: Bool)? {
            switch self {
            case .glyph(let source):
                guard let texels = source.rebuild() else { return nil }
                return (texels, true)
            case .hint(let bits):
                return (OutlineStore.hintTexels(bits), false)
            case .group(let values):
                return (values, false)
            case .diagram(let spec, let scale, let budget):
                guard case .success(let compiled) = OutlineBuilder.compileDiagramPath(spec, scale: scale, budget: budget)
                else { return nil }
                return (compiled.texels, true)
            }
        }
    }

    private struct Record: Sendable {
        let count: Int
        let source: Source
    }

    private static let gauge = MemoryGauge.heap("rune.text.outline.sources")
    private let lease = MemoryLease.empty(gauge: OutlineSources.gauge)
    private let lock = NSLock()
    private var records: [UInt32: Record] = [:]
    private var sourceBytes = 0
    private var acknowledged = 0

    var bytes: Int { Int(lease.bytes) }
    var uploaded: Int { lock.withLock { acknowledged } }

    func acceptUpload(through used: Int) {
        lock.withLock { acknowledged = max(acknowledged, used) }
    }

    private func add(_ source: Source, at record: UInt32, count: Int) {
        lock.withLock {
            records[record] = Record(count: count, source: source)
            sourceBytes += source.bytes
            let stride = MemoryLayout<UInt32>.stride + MemoryLayout<Record>.stride
            lease.set(Int64(sourceBytes + records.capacity * stride))
        }
    }

    func rememberGlyph(_ source: NativeOutlinePath, at address: UInt32, count: Int) {
        add(.glyph(StoredOutlinePath(source)), at: address, count: count)
    }

    func rememberHint(_ bits: [UInt32], at address: UInt32) {
        add(.hint(bits), at: address, count: 3)
    }

    func rememberGroup(_ values: [Texel], at address: UInt32) {
        add(.group(values), at: address, count: values.count)
    }

    func rememberDiagram(_ spec: DiagramPathSpec, scale: Float, budget: PathBudget, at address: UInt32, count: Int) {
        add(.diagram(spec, scale, budget), at: address, count: count)
    }

    func group(_ record: UInt32) -> [Texel]? {
        lock.withLock {
            guard case let .group(group)? = records[record]?.source else { return nil }
            return group
        }
    }

    /// Preserve only the path, hint and group descriptors needed for a CPU
    /// capture or a second renderer. No curve atlas or mask bytes are retained.
    /// A caller that pushed arbitrary packed texels may have no such descriptor.
    func subset(for jobs: [QueuedOutlineFill]) -> OutlineSources? {
        let selected = OutlineSources()
        return lock.withLock {
            func copy(_ address: UInt32, allowGroup: Bool) -> Bool {
                if address == 0 || selected.records[address] != nil { return true }
                guard let entry = records[address] else { return false }
                if case .group(let values) = entry.source {
                    guard allowGroup else { return false }
                    for i in stride(from: 3, to: values.count, by: 3) {
                        guard copy(values[i].x, allowGroup: false),
                              copy(values[i].y, allowGroup: false) else { return false }
                    }
                }
                selected.add(entry.source, at: address, count: entry.count)
                return true
            }
            for job in jobs {
                guard job.fill.record != 0,
                      copy(job.fill.record, allowGroup: job.fill.coverage == 4),
                      copy(job.fill.hint, allowGroup: false) else { return nil }
            }
            return selected
        }
    }

    /// Re-extract only the records used by this mask, translating hint and
    /// group references into a temporary store with its own address space.
    func rebuiltFill(_ fill: OutlineFillParams) -> (OutlineStore, OutlineFillParams)? {
        let local = OutlineStore()
        guard let result = rebuild(fill, in: local) else { return nil }
        return (local, result)
    }

    /// The caller owns a fresh or reset store, never the live glyph atlas.
    func rebuild(_ fill: OutlineFillParams, in local: OutlineStore) -> OutlineFillParams? {
        var remap: [UInt32: UInt32] = [0: 0]
        func copy(_ address: UInt32, allowGroup: Bool) -> UInt32? {
            if let translated = remap[address] { return translated }
            guard let record = lock.withLock({ records[address] }),
                  var data = record.source.rebuild(), data.values.count == record.count else { return nil }
            if case .group = record.source {
                guard allowGroup else { return nil }
                for i in stride(from: 3, to: data.values.count, by: 3) {
                    let glyph = data.values[i]
                    guard let at = copy(glyph.x, allowGroup: false),
                          let hint = copy(glyph.y, allowGroup: false) else { return nil }
                    data.values[i].x = at
                    data.values[i].y = hint
                }
            }
            guard let at = local.push(data.values, relative: data.relative) else { return nil }
            remap[address] = at
            return at
        }
        guard fill.record != 0, let record = copy(fill.record, allowGroup: fill.coverage == 4),
              let hint = copy(fill.hint, allowGroup: false) else { return nil }
        var next = fill
        next.record = record
        next.hint = hint
        return next
    }

    /// Re-create a discarded prefix at its original absolute addresses so
    /// old draw lists and later GPU uploads can both use the same snapshot.
    func restorePrefix(_ end: Int, into target: inout [Texel]) -> Bool {
        guard end > 1 else { return true }
        let records = lock.withLock { self.records }
        var at = 1
        while at < end {
            guard let record = records[UInt32(at)],
                  record.count > 0, record.count <= end - at,
                  let data = record.source.rebuild(), data.values.count == record.count else { return false }
            target.replaceSubrange(at..<(at + record.count), with: data.values)
            if data.relative {
                for i in at..<(at + 1 + Int(data.values[0].y)) { target[i].x &+= UInt32(at) }
            }
            at += record.count
        }
        return true
    }
}

/// Immutable tail plus the generation's reconstruction metadata. The GPU
/// normally reads just the tail. Consumers needing a complete CPU atlas ask
/// for it explicitly, without repopulating the runtime's storage.
final class OutlineAtlasPayload: Sendable {
    typealias Texel = SIMD4<UInt32>
    let base: Int
    let values: [Texel]
    let used: Int
    let sources: OutlineSources?

    init(base: Int, values: [Texel], used: Int, sources: OutlineSources?) {
        self.base = base
        self.values = values
        self.used = used
        self.sources = sources
    }

    func materialized() -> [Texel] {
        if base == 0 {
            guard sources != nil else { return values }
            let width = Int(OutlineStore.width)
            let padding = (used + width - 1) / width * width - values.count
            guard padding > 0 else { return values }
            return values + repeatElement(.zero, count: padding)
        }
        guard let sources, used >= base, used <= Int(OutlineStore.maxRows * OutlineStore.width) else { return [] }
        let width = Int(OutlineStore.width)
        var result = [Texel](repeating: .zero, count: (used + width - 1) / width * width)
        guard sources.restorePrefix(base, into: &result), values.count >= used - base else { return [] }
        result.replaceSubrange(base..<used, with: values.prefix(used - base))
        return result
    }

    func uploadData(after prior: Int) -> (base: Int, values: [Texel])? {
        guard used >= base, prior >= 0, prior <= used, values.count >= used - base else { return nil }
        if prior >= base { return (base, values) }
        let cpu = materialized()
        return cpu.count >= used ? (0, cpu) : nil
    }
}

extension GlyphAtlas {
    /// Transitioning from software painting requires an initial full upload,
    /// even if the previous renderer has drained all of its own dirty rows.
    func prepareGPUOutlines() {
        #if DEBUG && !os(WASI)
        guard fillRecorder == nil else { return }
        #endif
        withOutlineStore { store in
            if store.backing != .gpu {
                store.invalidate()
                store.setBacking(.gpu)
            }
            store.acceptCompletedUploads()
        }
    }
}

extension RenderOutlineAtlas {
    /// A renderer acknowledges only successful uploads. A callback for an
    /// earlier generation cannot discard records from a newer generation.
    func acknowledgeUpload() {
        payload.sources?.acceptUpload(through: usedTexels)
    }

    func descriptor(at record: UInt32) -> ArraySlice<SIMD4<UInt32>>? {
        guard let address = Int(exactly: record), address < usedTexels else { return nil }
        if address < payload.base {
            guard let group = payload.sources?.group(record) else { return nil }
            return group[...]
        }
        let local = address - payload.base
        guard local < payload.values.count else { return nil }
        return payload.values[local...].prefix(usedTexels - address)
    }
}
