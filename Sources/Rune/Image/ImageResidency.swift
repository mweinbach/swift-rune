/// High-resolution levels use a private texture. Smaller mips share a
/// persistent atlas page and remain drawable when the private levels leave.
public let BUDGET_HEAD_THRESHOLD: UInt32 = 64

public struct GpuBudget: Sendable, Equatable {
    public var resident: UInt64
    public var volatile: UInt64

    public init(resident: UInt64 = 0, volatile: UInt64 = 0) {
        self.resident = resident
        self.volatile = volatile
    }
}

public struct GpuStats: Sendable, Equatable {
    public var residentBytes: UInt64 = 0
    public var volatileBytes: UInt64 = 0
    /// Shared fixed-size tail pages live outside the resident head budget.
    public var tailBytes: UInt64 = 0
    public var textures: Int = 0
    public var unmanagedBytes: UInt64 = 0

    public init() {}
}

public enum HeadState: Sendable, Equatable {
    case resident, volatile
}

public enum HeadLookup: Sendable, Equatable {
    case resident, purged, missing
}

/// Controls the high-resolution texture on the owning graphics device.
/// Callbacks never run while the residency coordinator holds its lock.
public protocol GpuHeadControl: AnyObject, Sendable {
    /// Returns false when the backend must release the texture outright.
    func setVolatile() -> Bool
    /// Returns false if the OS already reclaimed the backing memory.
    func makeNonVolatile() -> Bool
    func purgeEmptyForTest() -> Bool
    func release()
}

public extension GpuHeadControl {
    func purgeEmptyForTest() -> Bool { false }
}

public struct HeadRegistration: Sendable {
    public let scope: UInt64
    public let sourceID: UInt64
    public let generation: UInt64
    public let bytes: UInt64
    public let atlasID: UInt64?
    /// Used only to create a weak liveness receipt at registration time.
    public let live: Pixels?
    public let control: (any GpuHeadControl)?
    public let supportsPurgeable: Bool

    public init(
        scope: UInt64, sourceID: UInt64, generation: UInt64, bytes: UInt64,
        live: Pixels? = nil, atlasID: UInt64? = nil,
        control: (any GpuHeadControl)? = nil, supportsPurgeable: Bool
    ) {
        self.scope = scope
        self.sourceID = sourceID
        self.generation = generation
        self.bytes = bytes
        self.atlasID = atlasID
        self.live = live
        self.control = control
        self.supportsPurgeable = supportsPurgeable
    }
}

public struct EndFrameBudgetPlan: Sendable, Equatable {
    public var excessTailBytes: UInt64 = 0

    public init(excessTailBytes: UInt64 = 0) {
        self.excessTailBytes = excessTailBytes
    }
}

public enum ImageResidency {
    private static let deviceScopeBit = UInt64(1) << 63

    public static func deviceScope(_ key: UInt64) -> UInt64 { key | deviceScopeBit }
    public static func atlasScope(_ id: UInt64) -> UInt64 { id & ~deviceScopeBit }

    public static func isBudgetHeadLevel(_ width: UInt32, _ height: UInt32) -> Bool {
        width > BUDGET_HEAD_THRESHOLD || height > BUDGET_HEAD_THRESHOLD
    }

    public static func isBudgetTailLevel(_ width: UInt32, _ height: UInt32) -> Bool {
        !isBudgetHeadLevel(width, height)
    }

    public static func headMipCount(baseSize: SIMD2<UInt32>, mipCount: Int) -> Int {
        var w = baseSize.x, h = baseSize.y, count = 0
        while count < mipCount && isBudgetHeadLevel(w, h) {
            count += 1
            w = max(1, w / 2)
            h = max(1, h / 2)
        }
        return count
    }

    public static func firstTailLevel(
        baseSize: SIMD2<UInt32>, mipCount: Int
    ) -> (level: Int, width: UInt32, height: UInt32)? {
        let level = headMipCount(baseSize: baseSize, mipCount: mipCount)
        guard level < mipCount else { return nil }
        if level == 0 {
            guard baseSize.x > 0, baseSize.y > 0 else { return nil }
            return (0, baseSize.x, baseSize.y)
        }
        return (level, max(1, baseSize.x >> level), max(1, baseSize.y >> level))
    }

    private static func bytes(
        _ size: SIMD2<UInt32>, _ count: Int, levelBytes: (UInt32, UInt32) -> UInt64
    ) -> UInt64 {
        var w = size.x, h = size.y, total: UInt64 = 0
        for _ in 0..<headMipCount(baseSize: size, mipCount: count) {
            let (sum, overflow) = total.addingReportingOverflow(levelBytes(w, h))
            guard !overflow else { return .max }
            total = sum
            w = max(1, w / 2)
            h = max(1, h / 2)
        }
        return total
    }

    public static func rgbaHeadBytes(baseSize: SIMD2<UInt32>, mipCount: Int) -> UInt64 {
        bytes(baseSize, mipCount) { width, height in
            let (n, overflow) = (UInt64(width) * UInt64(height)).multipliedReportingOverflow(by: 4)
            return overflow ? .max : n
        }
    }

    public static func blockHeadBytes(format: BlockFormat, baseSize: SIMD2<UInt32>, mipCount: Int) -> UInt64 {
        bytes(baseSize, mipCount) { width, height in
            UInt64(format.levelByteLen(width: width, height: height) ?? 0)
        }
    }
}

public extension ImageResidency {
    #if DEBUG
    /// Swift Testing runs suites concurrently. A scoped coordinator exercises
    /// the process-wide policy without changing unrelated renderer tests.
    @TaskLocal internal static var testCoordinator: ImageBudgetCoordinator?
    private static let process = ImageBudgetCoordinator()
    private static var shared: ImageBudgetCoordinator { testCoordinator ?? process }
    #else
    private static let shared = ImageBudgetCoordinator()
    #endif

    static func gpuBudgetActive() -> Bool { shared.active }
    static func gpuBudget() -> GpuBudget? { shared.gpuBudget }
    static func gpuStats() -> GpuStats { shared.stats }
    static func setGpuBudget(_ budget: GpuBudget?) {
        shared.setBudget(budget)
        if budget == nil { ImageUploaders.shared.retryPending() }
    }

    @discardableResult
    static func registerHead(_ registration: HeadRegistration) -> UInt64 {
        shared.register(registration)
    }

    static func attachHeadControl(
        scope: UInt64, sourceID: UInt64, generation: UInt64, bytes: UInt64,
        control: any GpuHeadControl, supportsPurgeable: Bool
    ) {
        shared.attach(
            scope: scope, sourceID: sourceID, generation: generation, bytes: bytes,
            control: control, supportsPurgeable: supportsPurgeable
        )
    }

    static func isHeadResident(scope: UInt64, sourceID: UInt64, generation: UInt64, allocID: UInt64 = 0) -> Bool {
        shared.state(scope: scope, sourceID: sourceID, generation: generation, allocID: allocID) == .resident
    }

    internal static func headAllocationID(scope: UInt64, sourceID: UInt64, generation: UInt64) -> UInt64 {
        shared.allocation(scope: scope, sourceID: sourceID, generation: generation)
    }

    static func isHeadTracked(
        scope: UInt64, sourceID: UInt64, generation: UInt64, allocID: UInt64 = 0
    ) -> Bool {
        shared.state(scope: scope, sourceID: sourceID, generation: generation, allocID: allocID) != nil
    }

    static func touchOrPromoteHead(
        scope: UInt64, sourceID: UInt64, generation: UInt64, atlasID: UInt64
    ) -> HeadLookup {
        shared.touch(scope: scope, sourceID: sourceID, generation: generation, atlasID: atlasID)
    }

    @discardableResult
    static func finishAtlasFrame(atlasID: UInt64, deferUnpinUntilSubmit: Bool) -> EndFrameBudgetPlan {
        shared.finish(atlasID: atlasID, deferUnpinUntilSubmit: deferUnpinUntilSubmit)
    }

    static func pinAtlasForSubmit(_ id: UInt64) { shared.pin(id, enabled: true) }
    static func unpinAtlasAfterSubmit(_ id: UInt64) { shared.pin(id, enabled: false) }
    static func evictDevice(_ key: UInt64) {
        shared.evict(scope: deviceScope(key))
        evictDeviceTails(key)
    }

    static func registerDeviceTailPage(deviceKey: UInt64, pageID: UInt64, bytes: UInt64) {
        shared.devicePage(device: deviceKey, pageID: pageID, bytes: bytes)
    }

    static func unregisterDeviceTailPage(deviceKey: UInt64, pageID: UInt64) {
        shared.devicePage(device: deviceKey, pageID: pageID, bytes: nil)
    }

    static func evictDeviceTails(_ deviceKey: UInt64) { shared.evictTails(device: deviceKey) }
    internal static var coordinator: ImageBudgetCoordinator { shared }

    static func demoteUnshownHeadsForAtlas(atlasID: UInt64, scope: UInt64) {
        shared.rest(atlasID: atlasID, scope: scope, unseen: false, critical: false)
    }

    static func demoteAllHeadsForAtlas(atlasID: UInt64, scope: UInt64) {
        shared.rest(atlasID: atlasID, scope: scope, unseen: true, critical: false)
    }

    static func evictHeadsOnCriticalPressure(atlasID: UInt64, scope: UInt64, unseen: Bool) {
        shared.rest(atlasID: atlasID, scope: scope, unseen: unseen, critical: true)
    }

    internal static func nextAtlasID() -> UInt64 { shared.nextAtlasID() }

    internal static func migrateScope(oldScope: UInt64, newScope: UInt64) {
        shared.migrate(oldScope: oldScope, newScope: newScope)
    }

    internal static func syncAtlasPages(
        atlasID: UInt64, tailPages: [(UInt64, UInt64)], unmanagedPages: [(UInt64, UInt64)]
    ) {
        shared.syncPages(atlasID: atlasID, tails: tailPages, unmanaged: unmanagedPages)
    }

    internal static func residentBytesForAtlas(atlasID: UInt64, scope: UInt64) -> UInt64 {
        shared.residentBytes(atlasID: atlasID, scope: scope)
    }

    internal static func unregisterAtlas(atlasID: UInt64, scope: UInt64, evictScopeOffscreen: Bool) {
        shared.unregister(atlasID: atlasID, scope: scope, evictScopeOffscreen: evictScopeOffscreen)
    }

    internal static func touchWarmSource(_ sourceID: UInt64) { shared.warm(sourceID) }
    static func purgeAllVolatileForTest() -> Int { shared.purgeAllVolatileForTest() }
    static func headStateForTest(_ id: UInt64) -> HeadState? { shared.headStateForTest(id) }
    static func setMockPurgeableForTest(_ value: Bool) { shared.setMockPurgeableForTest(value) }
    static func resetResidencyForTest() { shared.resetForTest() }
}

public extension ImageCache {
    /// Applies one budget to images across all caches, windows and devices.
    /// Passing nil restores the default lifetime of drawn textures.
    static func setGpuBudget(_ budget: GpuBudget?) { ImageResidency.setGpuBudget(budget) }
    static func gpuBudget() -> GpuBudget? { ImageResidency.gpuBudget() }
    static func gpuStats() -> GpuStats { ImageResidency.gpuStats() }
}
