import RunePerf

/// Per-outline-store geometry cache. Only the owner of the store mutates
/// it. The CPU geometry and GPU-resident record handles have separate limits
/// so CPU eviction never causes a duplicate upload within a generation.
public final class DiagramPathCache {
    public static let defaultMaxEntries = 256
    public static let defaultMaxBytes = 2 * 1024 * 1024
    public static let defaultMaxResidents = 2048
    private static let gauge = MemoryGauge.heap("rune.text.diagram_path_cache")

    private struct Entry {
        let spec: DiagramPathSpec
        let compiled: CompiledDiagramPath
        let bytes: Int
        var lastUsed: UInt64
    }

    struct Resident {
        let spec: DiagramPathSpec
        let generation: UInt64
        let record: UInt32
        let bbox: SIMD4<Float>
        let stats: DiagramBuildStats
    }

    private struct Signature: Equatable {
        let total, band, texels: Int

        init(_ budget: PathBudget) {
            total = budget.maxTotalCurves
            band = budget.maxCurvesPerBand
            texels = budget.effectiveMaxRecordTexels
        }
    }

    private struct Rejection {
        let secondaryHash: UInt64
        let commandCount: Int
        let reason: PathFallbackReason
        let signature: Signature?
        var lastUsed: UInt64
    }

    private var entries: [DiagramPathKey: Entry] = [:]
    private var residents: [DiagramPathKey: Resident] = [:]
    private var rejections: [DiagramPathKey: Rejection] = [:]
    private var clock: UInt64 = 0
    private var lease: MemoryLease?

    public private(set) var maxEntries: Int
    public private(set) var maxBytes: Int
    public private(set) var maxResidents = DiagramPathCache.defaultMaxResidents
    public private(set) var bytes = 0
    public private(set) var hits: UInt64 = 0
    public private(set) var misses: UInt64 = 0
    public private(set) var evictions: UInt64 = 0
    public private(set) var negativeHits: UInt64 = 0

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var residentCount: Int { residents.count }
    public var rejectedCount: Int { rejections.count }
    public var gaugeBytes: Int { Int(lease?.bytes ?? 0) }

    public init(
        maxEntries: Int = DiagramPathCache.defaultMaxEntries,
        maxBytes: Int = DiagramPathCache.defaultMaxBytes
    ) {
        self.maxEntries = max(0, maxEntries)
        self.maxBytes = max(0, maxBytes)
    }

    private func syncGauge() {
        let spare = (entries.capacity - entries.count) * MemoryLayout<(DiagramPathKey, Entry)>.stride
        let handles = residents.capacity * MemoryLayout<(DiagramPathKey, Resident)>.stride
        let rejected = rejections.capacity * MemoryLayout<(DiagramPathKey, Rejection)>.stride
        let total = bytes + spare + handles + rejected
        if total == 0 {
            lease = nil
        } else {
            if lease == nil { lease = MemoryLease.empty(gauge: Self.gauge) }
            lease?.set(Int64(total))
        }
    }

    public func setMaxResidents(_ limit: Int) {
        maxResidents = max(0, limit)
        if residents.count > maxResidents {
            let remove = Array(residents.keys.prefix(residents.count - maxResidents))
            for key in remove { residents.removeValue(forKey: key) }
            syncGauge()
        }
    }

    public func setLimits(maxEntries: Int, maxBytes: Int) {
        self.maxEntries = max(0, maxEntries)
        self.maxBytes = max(0, maxBytes)
        while count > self.maxEntries || bytes > self.maxBytes { evictOldest() }
        syncGauge()
    }

    public func contains(_ spec: DiagramPathSpec) -> Bool {
        entries[spec.key()]?.spec.commands == spec.commands
    }

    private func cost(_ spec: DiagramPathSpec, _ compiled: CompiledDiagramPath) -> Int {
        spec.heapBytes + compiled.heapBytes + MemoryLayout<(DiagramPathKey, Entry)>.stride
    }

    func canCache(_ spec: DiagramPathSpec, _ compiled: CompiledDiagramPath) -> Bool {
        maxEntries > 0 && cost(spec, compiled) <= maxBytes
    }

    func canTrackResident(_ spec: DiagramPathSpec) -> Bool {
        maxResidents > 0 && (residents.count < maxResidents || residents[spec.key()] != nil)
    }

    func resident(_ spec: DiagramPathSpec, generation: UInt64, touch: Bool) -> Resident? {
        let key = spec.key()
        guard let hit = residents[key], hit.generation == generation,
              hit.spec.commands == spec.commands else { return nil }
        if touch {
            clock &+= 1
            hits &+= 1
            if entries[key]?.spec.commands == spec.commands { entries[key]?.lastUsed = clock }
        }
        return hit
    }

    func record(_ spec: DiagramPathSpec, generation: UInt64, index: UInt32, compiled: CompiledDiagramPath) {
        guard canTrackResident(spec) else { return }
        residents[spec.key()] = Resident(spec: spec, generation: generation, record: index,
                                         bbox: compiled.bbox, stats: compiled.stats)
        syncGauge()
    }

    func clearResidents() {
        residents.removeAll(keepingCapacity: true)
        syncGauge()
    }

    func lookupCompiled(_ spec: DiagramPathSpec) -> CompiledDiagramPath? {
        let key = spec.key()
        guard let entry = entries[key], entry.spec.commands == spec.commands else { return nil }
        clock &+= 1
        hits &+= 1
        entries[key]?.lastUsed = clock
        return entry.compiled
    }

    func noteMiss() { misses &+= 1 }

    private func evictOldest() {
        guard let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed }) else { return }
        entries.removeValue(forKey: oldest.key)
        bytes -= oldest.value.bytes
        evictions &+= 1
    }

    @discardableResult
    public func insertCompiled(_ spec: DiagramPathSpec, compiled: CompiledDiagramPath) -> Bool {
        let size = cost(spec, compiled)
        guard maxEntries > 0, size <= maxBytes else { return false }
        let key = spec.key()
        rejections.removeValue(forKey: key)
        if let previous = entries.removeValue(forKey: key) { bytes -= previous.bytes }
        while count >= maxEntries || bytes > maxBytes - size { evictOldest() }
        clock &+= 1
        entries[key] = Entry(spec: spec, compiled: compiled, bytes: size, lastUsed: clock)
        bytes += size
        syncGauge()
        return true
    }

    /// Rejected paths can contain many commands. Keep an independent byte
    /// hash for collisions without retaining the underlying command array.
    private func secondaryHash(_ spec: DiagramPathSpec) -> UInt64 {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ byte: UInt8) {
            value = (value ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        func coordinate(_ v: Float) {
            let bits = v == 0 ? 0 : (v.isNaN ? Float.nan.bitPattern : v.bitPattern)
            for offset in stride(from: 0, to: 32, by: 8) { mix(UInt8(truncatingIfNeeded: bits >> offset)) }
        }
        for offset in stride(from: 0, to: 64, by: 8) {
            mix(UInt8(truncatingIfNeeded: UInt64(spec.commands.count) >> offset))
        }
        for command in spec.commands {
            switch command {
            case .moveTo: mix(1)
            case .lineTo: mix(2)
            case .quadTo: mix(3)
            case .cubicTo: mix(4)
            case .close: mix(5)
            }
            command.forEachPoint { p in coordinate(p.x); coordinate(p.y) }
        }
        return value
    }

    func lookupRejection(_ spec: DiagramPathSpec, budget: PathBudget) -> PathFallbackReason? {
        let key = spec.key()
        guard let entry = rejections[key], entry.commandCount == spec.commands.count,
              entry.signature == nil || entry.signature == Signature(budget),
              entry.secondaryHash == secondaryHash(spec) else { return nil }
        negativeHits &+= 1
        clock &+= 1
        rejections[key]?.lastUsed = clock
        return entry.reason
    }

    func recordRejection(_ spec: DiagramPathSpec, reason: PathFallbackReason, budget: PathBudget) {
        let signature: Signature?
        switch reason {
        case .emptyPath, .nonFiniteGeometry, .openContour, .selfIntersecting:
            signature = nil
        case .totalCurveBudgetExceeded, .bandCurveBudgetExceeded, .recordOffsetOverflow:
            signature = Signature(budget)
        default:
            // Capacity and projected area vary across stores and frames.
            return
        }
        let key = spec.key()
        if rejections.count >= 256, rejections[key] == nil,
           let oldest = rejections.min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            rejections.removeValue(forKey: oldest.key)
        }
        clock &+= 1
        rejections[key] = Rejection(secondaryHash: secondaryHash(spec), commandCount: spec.commands.count,
                                    reason: reason, signature: signature, lastUsed: clock)
        syncGauge()
    }

    public func trimUnused() {
        func shrink<T>(_ storage: inout [DiagramPathKey: T]) {
            if storage.isEmpty {
                storage = [:]
            } else if storage.capacity > max(16, storage.count * 2) {
                storage = Dictionary(uniqueKeysWithValues: storage.map { ($0.key, $0.value) })
            }
        }
        shrink(&entries)
        shrink(&residents)
        shrink(&rejections)
        syncGauge()
    }

    func trimUnused(generation: UInt64) {
        if residents.values.contains(where: { $0.generation != generation }) {
            residents = residents.filter { $0.value.generation == generation }
        }
        trimUnused()
    }

    public func release() {
        entries = [:]
        residents = [:]
        rejections = [:]
        bytes = 0
        syncGauge()
    }
}

/// Classify an authored path against the current store without touching the
/// cache counters or uploading any records.
public func classifyDiagramPath(
    _ spec: DiagramPathSpec, transform: DiagramPathTransform, budget: PathBudget = .default,
    store: OutlineStore? = nil
) -> PathBackendChoice {
    if store?.support.drawsOutlines == false { return .fallbackTriangulated(.outlinesUnavailable) }
    switch compileDiagramPath(spec, transform: transform, budget: budget) {
    case .failure(let reason):
        return .fallbackTriangulated(reason)
    case .success(let compiled):
        if let store, !store.canResolve(spec, compiled: compiled, budget: budget) {
            return .fallbackTriangulated(.outlineStoreCapacity)
        }
        return .analyticFill
    }
}
