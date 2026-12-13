import Foundation

/// A byte in either the logical GPU backing or the CPU allocator.
public enum MemoryDomain: String, Sendable {
    case gpuLogical = "gpu_logical"
    case cpuHeap = "cpu_heap"
}

public enum ResourceOwner: String, CaseIterable, Sendable {
    case gpuGlyphAtlas = "gpu_glyph_atlas"
    case cpuGlyphAtlas = "cpu_glyph_atlas"
    case imageAtlas = "image_atlas"
    case layerSurfaces = "layer_surfaces"
    case blurSurfaces = "blur_surfaces"
    case nativeSurfaceImports = "native_surface_imports"
    case stagingRings = "staging_rings"
    case instanceBuffers = "instance_buffers"

    public var domain: MemoryDomain { self == .cpuGlyphAtlas ? .cpuHeap : .gpuLogical }
}

private extension FixedWidthInteger where Self: UnsignedInteger {
    func addingClamped(_ other: Self) -> Self {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? .max : sum
    }
    func multiplyingClamped(_ other: Self) -> Self {
        let (product, overflow) = multipliedReportingOverflow(by: other)
        return overflow ? .max : product
    }
}

/// Logical bytes before backend-specific row padding or texture compression.
/// Tiny levels keep one texel per layer. All arithmetic saturates on overflow.
public func mipChainBytes(width: UInt32, height: UInt32, mips: UInt32, layers: UInt32, bytesPerPixel: UInt64) -> UInt64 {
    guard width > 0, height > 0, mips > 0, layers > 0, bytesPerPixel > 0 else { return 0 }
    var pixels: UInt64 = 0
    var w = UInt64(width), h = UInt64(height), levels = mips
    while levels > 0, w > 1 || h > 1 {
        pixels = pixels.addingClamped(w * h)
        w = max(1, w / 2)
        h = max(1, h / 2)
        levels -= 1
    }
    return pixels.addingClamped(UInt64(levels)).multiplyingClamped(bytesPerPixel).multiplyingClamped(UInt64(layers))
}

/// Bytes charged to one resource owner. Classifications are disjoint and
/// bounded by the total allocation. Used bytes measure live content only.
public struct OwnerResidency: Equatable, Sendable {
    public private(set) var allocatedBytes: UInt64 = 0
    public private(set) var usedBytes: UInt64 = 0
    public private(set) var pinnedBytes: UInt64 = 0
    public private(set) var evictableBytes: UInt64 = 0
    public private(set) var inFlightBytes: UInt64 = 0
    public private(set) var allocations: UInt32 = 0

    public static let zero = OwnerResidency()
    public init() {}

    public mutating func addPinned(_ allocated: UInt64, _ used: UInt64, _ allocations: UInt32 = 1) {
        addClassified(allocated: allocated, used: used, pinned: allocated, allocations: allocations)
    }

    public mutating func addEvictable(_ allocated: UInt64, _ used: UInt64, _ allocations: UInt32 = 1) {
        addClassified(allocated: allocated, used: used, evictable: allocated, allocations: allocations)
    }

    public mutating func addInFlight(_ allocated: UInt64, _ used: UInt64, _ allocations: UInt32 = 1) {
        addClassified(allocated: allocated, used: used, inFlight: allocated, allocations: allocations)
    }

    public mutating func addClassified(
        allocated: UInt64, used: UInt64, pinned: UInt64 = 0,
        evictable: UInt64 = 0, inFlight: UInt64 = 0, allocations count: UInt32 = 1
    ) {
        let p = min(pinned, allocated)
        let e = min(evictable, allocated - p)
        let f = min(inFlight, allocated - p - e)
        allocatedBytes = allocatedBytes.addingClamped(allocated)
        usedBytes = usedBytes.addingClamped(min(used, allocated))
        pinnedBytes = pinnedBytes.addingClamped(p)
        evictableBytes = evictableBytes.addingClamped(e)
        inFlightBytes = inFlightBytes.addingClamped(f)
        allocations = allocations.addingClamped(count)
    }

    public static func += (lhs: inout Self, rhs: Self) {
        lhs.allocatedBytes = lhs.allocatedBytes.addingClamped(rhs.allocatedBytes)
        lhs.usedBytes = lhs.usedBytes.addingClamped(rhs.usedBytes)
        lhs.pinnedBytes = lhs.pinnedBytes.addingClamped(rhs.pinnedBytes)
        lhs.evictableBytes = lhs.evictableBytes.addingClamped(rhs.evictableBytes)
        lhs.inFlightBytes = lhs.inFlightBytes.addingClamped(rhs.inFlightBytes)
        lhs.allocations = lhs.allocations.addingClamped(rhs.allocations)
    }

    public func checkInvariants() -> Bool {
        usedBytes <= allocatedBytes && pinnedBytes.addingClamped(evictableBytes).addingClamped(inFlightBytes) <= allocatedBytes
    }
}

public struct WindowResidency: Equatable, Sendable {
    public let deviceEpoch: UInt64
    public let windowID: UInt64
    public private(set) var owners: [ResourceOwner: OwnerResidency] = [:]

    public init(deviceEpoch: UInt64 = 0, windowID: UInt64 = 0) {
        self.deviceEpoch = deviceEpoch
        self.windowID = windowID
    }

    public subscript(_ owner: ResourceOwner) -> OwnerResidency {
        get { owners[owner] ?? .zero }
        set { owners[owner] = newValue == .zero ? nil : newValue }
    }

    public func owner(_ key: ResourceOwner) -> OwnerResidency { self[key] }
    private func sum(_ domain: MemoryDomain) -> OwnerResidency {
        var total = OwnerResidency.zero
        for (owner, bytes) in owners where owner.domain == domain { total += bytes }
        return total
    }
    public var gpuLogicalTotals: OwnerResidency { sum(.gpuLogical) }
    public var cpuHeapTotals: OwnerResidency { sum(.cpuHeap) }
    public var totalEvictableGPUBytes: UInt64 { gpuLogicalTotals.evictableBytes }
    public var totalEvictableCPUBytes: UInt64 { cpuHeapTotals.evictableBytes }
    public func checkInvariants() -> Bool { owners.values.allSatisfy { $0.checkInvariants() } }
}

/// The device epoch is part of a handle's identity. Drivers can reuse numeric
/// handles when a lost device is replaced.
public struct SharedHandleKey: Hashable, Sendable {
    public var deviceEpoch: UInt64
    public var owner: ResourceOwner
    public var handleID: UInt64
    public init(deviceEpoch: UInt64, owner: ResourceOwner, handleID: UInt64) {
        self.deviceEpoch = deviceEpoch
        self.owner = owner
        self.handleID = handleID
    }
}

public struct SharedAllocation: Equatable, Sendable {
    public var key: SharedHandleKey
    public var residency: OwnerResidency
    public init(key: SharedHandleKey, residency: OwnerResidency) {
        self.key = key
        self.residency = residency
    }
}

public struct LedgerSummary: Equatable, Sendable {
    public fileprivate(set) var deviceEpoch: UInt64?
    public fileprivate(set) var windowCount = 0
    public fileprivate(set) var sharedHandleCount = 0
    fileprivate var totals = WindowResidency()
    public var owners: [ResourceOwner: OwnerResidency] { totals.owners }
    public var gpuLogical: OwnerResidency { totals.gpuLogicalTotals }
    public var cpuHeap: OwnerResidency { totals.cpuHeapTotals }
    public func owner(_ key: ResourceOwner) -> OwnerResidency { totals[key] }
    public func checkInvariants() -> Bool {
        totals.checkInvariants() && gpuLogical.checkInvariants() && cpuHeap.checkInvariants()
    }
}

/// Per-window allocations plus process-shared resources, charged once for
/// each distinct handle while any window still holds it.
public struct ResidencyLedger: Sendable {
    private struct SharedEntry: Sendable {
        var residency: OwnerResidency
        var windows: Set<UInt64>
    }

    private var windows: [UInt64: WindowResidency] = [:]
    private var shared: [SharedHandleKey: SharedEntry] = [:]
    public init() {}

    public mutating func recordWindow(_ snapshot: WindowResidency) {
        windows[snapshot.windowID] = snapshot
    }

    public mutating func recordShared(windowID: UInt64, allocation: SharedAllocation) {
        let key = allocation.key
        shared[key, default: SharedEntry(residency: allocation.residency, windows: [])].windows.insert(windowID)
        shared[key]?.residency = allocation.residency
    }

    public mutating func releaseShared(windowID: UInt64, key: SharedHandleKey) {
        shared[key]?.windows.remove(windowID)
        if shared[key]?.windows.isEmpty == true { shared.removeValue(forKey: key) }
    }

    public mutating func removeWindow(_ windowID: UInt64) {
        windows.removeValue(forKey: windowID)
        for key in shared.keys { releaseShared(windowID: windowID, key: key) }
    }

    private mutating func retainEpochs(_ keep: (UInt64) -> Bool) -> Int {
        let before = windows.count + shared.count
        windows = windows.filter { keep($0.value.deviceEpoch) }
        shared = shared.filter { keep($0.key.deviceEpoch) }
        return before - windows.count - shared.count
    }

    @discardableResult public mutating func advanceDeviceEpoch(_ newEpoch: UInt64) -> Int {
        retainEpochs { $0 >= newEpoch }
    }

    @discardableResult public mutating func purgeDeviceEpoch(_ lostEpoch: UInt64) -> Int {
        retainEpochs { $0 != lostEpoch }
    }

    public func window(_ windowID: UInt64) -> WindowResidency? { windows[windowID] }

    public func aggregate(forEpoch onlyEpoch: UInt64? = nil) -> LedgerSummary {
        var result = LedgerSummary()
        for window in windows.values where onlyEpoch == nil || window.deviceEpoch == onlyEpoch {
            result.windowCount += 1
            result.deviceEpoch = max(result.deviceEpoch ?? 0, window.deviceEpoch)
            for (owner, value) in window.owners { result.totals[owner] += value }
        }
        for (key, entry) in shared where onlyEpoch == nil || key.deviceEpoch == onlyEpoch {
            result.sharedHandleCount += 1
            result.deviceEpoch = max(result.deviceEpoch ?? 0, key.deviceEpoch)
            result.totals[key.owner] += entry.residency
        }
        return result
    }

    public func formatPoolReport() -> String {
        let summary = aggregate()
        let gpu = summary.gpuLogical, cpu = summary.cpuHeap
        var report = "ledger windows=\(summary.windowCount) shared=\(summary.sharedHandleCount) epoch=\(summary.deviceEpoch ?? 0)"
        report += " gpu_logical_alloc=\(gpu.allocatedBytes) gpu_logical_evictable=\(gpu.evictableBytes)"
        report += " cpu_heap_alloc=\(cpu.allocatedBytes) cpu_heap_evictable=\(cpu.evictableBytes)\n"
        for key in ResourceOwner.allCases {
            let value = summary.owner(key)
            report += "owner=\(key.rawValue) domain=\(key.domain.rawValue) alloc=\(value.allocatedBytes) used=\(value.usedBytes)"
            report += " pinned=\(value.pinnedBytes) evictable=\(value.evictableBytes)"
            report += " in_flight=\(value.inFlightBytes) count=\(value.allocations)\n"
        }
        return report
    }
}

private final class ResidencyRegistry: @unchecked Sendable {
    static let shared = ResidencyRegistry()
    private let lock = NSLock()
    private var tracking = false
    private var ledger = ResidencyLedger()

    func setEnabled(_ enabled: Bool) { lock.withLock { tracking = enabled } }
    var enabled: Bool { lock.withLock { tracking } }
    func withLedger<T>(_ body: (inout ResidencyLedger) -> T) -> T { lock.withLock { body(&ledger) } }
}

public func setResidencyTracking(_ enabled: Bool) { ResidencyRegistry.shared.setEnabled(enabled) }
public func residencyTrackingEnabled() -> Bool { ResidencyRegistry.shared.enabled }
public func residencyLedgerSnapshot() -> LedgerSummary { ResidencyRegistry.shared.withLedger { $0.aggregate() } }
public func windowResidencySnapshot(_ windowID: UInt64) -> WindowResidency? {
    ResidencyRegistry.shared.withLedger { $0.window(windowID) }
}
public func publishWindowResidency(_ snapshot: WindowResidency) {
    ResidencyRegistry.shared.withLedger { $0.recordWindow(snapshot) }
}
public func removeWindowResidency(_ windowID: UInt64) {
    ResidencyRegistry.shared.withLedger { $0.removeWindow(windowID) }
}
public func purgeLostDeviceEpoch(_ epoch: UInt64) {
    ResidencyRegistry.shared.withLedger { _ = $0.purgeDeviceEpoch(epoch) }
}

/// Logical layer pools are a breakdown of the layer-surface owner. They
/// remain separate from owner totals so consumers cannot count them twice.
public enum LayerSurfaceClass: String, CaseIterable, Sendable {
    case activeMonolithic = "active_monolithic"
    case retainedMonolithic = "retained_monolithic"
    case activeTiled = "active_tiled"
    case retainedTiled = "retained_tiled"
    case shaderScratch = "shader_scratch"
    case spare
    case scrollFadeBlur = "scroll_fade_blur"
    case sharedSlabs = "shared_slabs"
    case retainedDamage = "retained_damage"
}

public struct LayerSurfacePools: Sendable, Equatable {
    private var values: [LayerSurfaceClass: OwnerResidency] = [:]
    public init() {}
    public subscript(_ pool: LayerSurfaceClass) -> OwnerResidency {
        get { values[pool] ?? .zero }
        set { values[pool] = newValue == .zero ? nil : newValue }
    }

    public var total: OwnerResidency { values.values.reduce(into: .zero) { $0 += $1 } }
    public var isEmpty: Bool { values.isEmpty }
    public func reconciles(with owner: OwnerResidency) -> Bool { total == owner }
    public func checkInvariants() -> Bool { values.values.allSatisfy { $0.checkInvariants() } }
    public func formatReport(prefix: String = "") -> String {
        var result = ""
        for pool in LayerSurfaceClass.allCases {
            let value = self[pool]
            result += "\(prefix)pool=\(pool.rawValue) alloc=\(value.allocatedBytes) used=\(value.usedBytes)"
            result += " pinned=\(value.pinnedBytes) evictable=\(value.evictableBytes)"
            result += " in_flight=\(value.inFlightBytes) count=\(value.allocations)\n"
        }
        return result
    }
}

public enum ResidencyDetail: UInt8, Sendable {
    case owners = 0
    case layerPools = 1
    public init(byte: UInt8) { self = Self(rawValue: byte) ?? .owners }
}

public struct ResidencySample: Sendable, Equatable {
    public let residency: WindowResidency
    public let layerPools: LayerSurfacePools?
    public init(residency: WindowResidency, layerPools: LayerSurfacePools? = nil) {
        self.residency = residency
        self.layerPools = layerPools
    }
    public func reconciles() -> Bool { layerPools?.reconciles(with: residency[.layerSurfaces]) ?? true }
}
