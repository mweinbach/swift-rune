import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

// MARK: - Timestamp Counter-Set Support (`ed8e5d46b`, `metal/query.rs`)

/// Portable timestamp query support check requiring both stage-boundary sampling and a
/// `"timestamp"` counter set (`ed8e5d46b`).
public enum MetalTimestampSupport {
    public static let timestampCounterSetName = "timestamp"

    public static func isSupported(stageBoundary: Bool, counterSetNames: [String]) -> Bool {
        stageBoundary && counterSetNames.contains(timestampCounterSetName)
    }
}

// MARK: - Raw Texture & View Descriptor Clamping (`ed8e5d46b`, `metal/resource.rs`)

/// Metadata normalized by `texture_from_raw` so mip and array layer counts are always at least 1 (`ed8e5d46b`).
public struct MetalRawTextureMetadata: Sendable, Equatable {
    public let width: UInt32
    public let height: UInt32
    public let mips: UInt32
    public let layers: UInt32
    public let sampleCount: UInt32
    public let dimension: GpuTextureDimension
    public let format: GpuTextureFormat

    public init(
        width: UInt32,
        height: UInt32,
        depthOrArrayLayers: UInt32,
        mipLevelCount: UInt32,
        sampleCount: UInt32 = 1,
        dimension: GpuTextureDimension = .d2,
        format: GpuTextureFormat = .rgba8Unorm
    ) {
        self.width = width
        self.height = height
        self.mips = max(mipLevelCount, 1)
        self.layers = max(depthOrArrayLayers, 1)
        self.sampleCount = max(sampleCount, 1)
        self.dimension = dimension
        self.format = format
    }

    /// Resolves a texture view's `(baseMip, mips, baseLayer, layers)` range without underflow (`ed8e5d46b`).
    public func viewRange(
        baseMipLevel: UInt32 = 0,
        mipLevelCount: UInt32? = nil,
        baseArrayLayer: UInt32 = 0,
        arrayLayerCount: UInt32? = nil
    ) -> LazyTextureInit.SubresourceRange {
        let resolvedMips = max(
            mipLevelCount ?? (mips > baseMipLevel ? mips - baseMipLevel : 0),
            1
        )
        let resolvedLayers = max(
            arrayLayerCount ?? (layers > baseArrayLayer ? layers - baseArrayLayer : 0),
            1
        )
        return LazyTextureInit.SubresourceRange(
            baseMip: baseMipLevel,
            mips: resolvedMips,
            baseLayer: baseArrayLayer,
            layers: resolvedLayers
        )
    }
}

// MARK: - Staging Row, Buffer & Texture Rect Math (`ed8e5d46b`, `crates/rune-staging`)

/// Overflow-safe staging buffer and texture-upload math matching `crates/rune-staging` (`ed8e5d46b`).
public enum GpuStagingMath {
    public static let copyBytesPerRowAlignment: UInt32 = 256

    /// Row stride in bytes for `width` pixels at `bytesPerPixel` bytes each, rounded up to 256.
    /// Saturates to the largest 256-aligned `UInt32` when the product would exceed `UInt32.max`.
    public static func paddedRowBytes(width: UInt32, bytesPerPixel: UInt32) -> UInt32 {
        let align = UInt64(copyBytesPerRowAlignment)
        let raw = UInt64(width) * UInt64(bytesPerPixel)
        let blocks = raw == 0 ? 0 : ((raw - 1) / align) + 1
        let (padded, ov) = blocks.multipliedReportingOverflow(by: align)
        let maxAligned = (UInt64(UInt32.max) / align) * align
        if ov || padded > maxAligned {
            return UInt32(maxAligned)
        }
        return UInt32(padded)
    }

    /// Copies `height` tightly packed rows of `rowBytes` each out of a buffer whose rows are
    /// `paddedRow` bytes apart, stopping at the first row `data` does not hold whole.
    public static func unpadRows(
        _ data: [UInt8],
        rowBytes: Int,
        height: UInt32,
        paddedRow: UInt32
    ) -> [UInt8] {
        guard rowBytes >= 0, height > 0 else { return [] }
        let h = Int(height)
        let (total, totalOv) = rowBytes.multipliedReportingOverflow(by: h)
        let reserve = totalOv ? data.count : min(total, data.count)
        var out: [UInt8] = []
        out.reserveCapacity(reserve)
        let stride = Int(paddedRow)
        for y in 0..<h {
            let (start, sOv) = y.multipliedReportingOverflow(by: stride)
            if sOv { break }
            let (end, eOv) = start.addingReportingOverflow(rowBytes)
            if eOv || end > data.count { break }
            out.append(contentsOf: data[start..<end])
        }
        return out
    }

    /// Next power-of-two capacity for `GrowBuffer`, falling back to `count` when past the largest
    /// representable power of two (`ed8e5d46b`).
    public static func growCapacity(for count: Int) -> Int {
        guard count > 0 else { return 0 }
        let maxPow2 = 1 << (Int.bitWidth - 2)
        if count > maxPow2 {
            return count
        }
        var cap = 1
        while cap < count {
            cap <<= 1
        }
        return cap
    }

    /// Saturating byte size for `GrowBuffer` allocation (`ed8e5d46b`).
    public static func growBufferByteSize(capacity: Int, stride: Int, minBytes: UInt64) -> UInt64 {
        guard capacity > 0, stride > 0 else { return minBytes }
        let (bytes, ov) = UInt64(capacity).multipliedReportingOverflow(by: UInt64(stride))
        return max(ov ? UInt64.max : bytes, minBytes)
    }

    /// Overflow-free `Readback.rowBytes` widened to `Int` before multiplying (`ed8e5d46b`).
    public static func readbackRowBytes(width: UInt32, bytesPerPixel: UInt32) -> Int {
        Int(width) * Int(bytesPerPixel)
    }

    /// Validates a staging rectangle write against mip 0 of a texture (`ed8e5d46b`).
    /// Returns the tightly packed byte length if valid, or `nil` for combined depth-stencil
    /// formats (no single block size), zero dimensions, overflow, out-of-bounds rect, or short data.
    public static func validateTextureRect(
        format: GpuTextureFormat,
        textureWidth: UInt32,
        textureHeight: UInt32,
        x: UInt32,
        y: UInt32,
        width: UInt32,
        height: UInt32,
        dataLength: Int
    ) -> Int? {
        guard width > 0, height > 0 else { return nil }
        guard let block = format.blockCopySize(aspect: .all) else { return nil }
        let (row, rowOv) = width.multipliedReportingOverflow(by: block)
        guard !rowOv, row > 0 else { return nil }
        let (xEnd, xOv) = x.addingReportingOverflow(width)
        let (yEnd, yOv) = y.addingReportingOverflow(height)
        guard !xOv, xEnd <= textureWidth, !yOv, yEnd <= textureHeight else { return nil }
        let (byteLen, lenOv) = Int(row).multipliedReportingOverflow(by: Int(height))
        guard !lenOv, dataLength >= byteLen else { return nil }
        return byteLen
    }

    /// Validates a full-width row write starting at `y` (`ed8e5d46b`).
    public static func validateTextureRows(
        format: GpuTextureFormat,
        textureWidth: UInt32,
        textureHeight: UInt32,
        y: UInt32,
        dataLength: Int
    ) -> (rowBytes: Int, rowCount: UInt32, byteLength: Int)? {
        guard let block = format.blockCopySize(aspect: .all) else { return nil }
        let (row, rowOv) = textureWidth.multipliedReportingOverflow(by: block)
        guard !rowOv, row > 0 else { return nil }
        let rawCount = dataLength / Int(row)
        guard rawCount > 0 else { return nil }
        let count = UInt32(min(rawCount, Int(UInt32.max)))
        guard let byteLen = validateTextureRect(
            format: format,
            textureWidth: textureWidth,
            textureHeight: textureHeight,
            x: 0,
            y: y,
            width: textureWidth,
            height: count,
            dataLength: dataLength
        ) else {
            return nil
        }
        return (Int(row), count, byteLen)
    }
}

// MARK: - Command Retirement: Reap vs Retire (`ed8e5d46b`, `metal/submit.rs`, `store.rs`, `resource.rs`)

/// Tracks in-flight GPU references to a shared Metal buffer or texture (`metal::resource::Uses`).
public final class MetalResourceUseCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int = 0

    public init() {}

    public var activeCount: Int {
        lock.withLock { count }
    }

    public func increment() {
        lock.withLock { count += 1 }
    }

    public func decrement() {
        lock.withLock { count = max(0, count - 1) }
    }

    /// True when no recorded or in-flight command buffer holds this resource; calls `reap()`
    /// once (running NO user callbacks) if currently busy (`ed8e5d46b`).
    public func isIdle(reaping queue: MetalCommandRetirementQueue) -> Bool {
        if activeCount == 0 { return true }
        _ = queue.reap()
        return activeCount == 0
    }
}

/// Models Metal command-buffer retirement with separated `reap()` and `retire()` phases (`ed8e5d46b`).
///
/// - `reap()` frees completed command buffers and releases their keep lists without running
///   map/work-done callbacks, so `Queue.writeBuffer` / `Queue.writeTexture` / in-place staging
///   writes never re-enter caller-held locks.
/// - `retire()` (used by `Device.poll` and `Queue.submit`) reaps completed command buffers AND
///   dispatches all ready callbacks one at a time outside the lock.
public final class MetalCommandRetirementQueue: @unchecked Sendable {
    private struct PendingSubmission {
        let serial: UInt64
        var completed: Bool
        var keep: [MetalResourceUseCounter]
    }

    private struct QueuedCallback {
        let afterSerial: UInt64
        let body: @Sendable () -> Void
    }

    private let lock = NSLock()
    private var nextSerial: UInt64 = 1
    private var retiredSerial: UInt64 = 0
    private var pending: [PendingSubmission] = []
    private var callbacks: [QueuedCallback] = []

    public init() {}

    public var pendingCount: Int {
        lock.withLock { pending.count }
    }

    public var queuedCallbackCount: Int {
        lock.withLock { callbacks.count }
    }

    /// Submits a command buffer that keeps `resources` alive until retired.
    /// Dispatches any callbacks ready from earlier completed work, matching `Queue::submit`.
    @discardableResult
    public func submit(keep resources: [MetalResourceUseCounter] = []) -> UInt64 {
        _ = retire()
        for r in resources {
            r.increment()
        }
        return lock.withLock {
            let serial = nextSerial
            nextSerial &+= 1
            pending.append(PendingSubmission(serial: serial, completed: false, keep: resources))
            return serial
        }
    }

    /// Marks `serial` completed on the GPU without retiring it yet.
    public func markCompleted(_ serial: UInt64) {
        lock.withLock {
            if let idx = pending.firstIndex(where: { $0.serial == serial }) {
                pending[idx].completed = true
            }
        }
    }

    /// Marks all currently submitted command buffers completed without retiring them yet.
    public func markAllCompleted() {
        lock.withLock {
            for idx in pending.indices {
                pending[idx].completed = true
            }
        }
    }

    /// Enqueues a work-done or buffer-map callback waiting on the most recently submitted serial.
    public func onSubmittedWorkDone(_ callback: @escaping @Sendable () -> Void) {
        lock.withLock {
            let target = nextSerial > 1 ? (nextSerial - 1) : 0
            callbacks.append(QueuedCallback(afterSerial: target, body: callback))
        }
    }

    /// Releases completed command buffers and their keep lists WITHOUT running callbacks (`ed8e5d46b`).
    @discardableResult
    public func reap() -> UInt64 {
        retireInner(runCallbacks: false)
    }

    /// Releases completed command buffers and runs ready callbacks one at a time outside the lock (`ed8e5d46b`).
    @discardableResult
    public func retire() -> UInt64 {
        retireInner(runCallbacks: true)
    }

    /// Alias for `Device.poll`: retires completed work and dispatches ready callbacks.
    @discardableResult
    public func poll() -> UInt64 {
        retire()
    }

    /// Attempts an in-place write (such as `Queue.writeBuffer` or `Queue.writeTexture`):
    /// reaps completed command buffers without running callbacks if `resource` appears busy,
    /// then invokes `write` if idle (`ed8e5d46b`).
    @discardableResult
    public func writeIdle(resource: MetalResourceUseCounter, _ write: () -> Void) -> Bool {
        if !resource.isIdle(reaping: self) {
            return false
        }
        write()
        return true
    }

    private func retireInner(runCallbacks: Bool) -> UInt64 {
        var releasedKeeps: [[MetalResourceUseCounter]] = []
        let done: UInt64 = lock.withLock {
            while let first = pending.first, first.completed {
                let removed = pending.removeFirst()
                retiredSerial = max(retiredSerial, removed.serial)
                if !removed.keep.isEmpty {
                    releasedKeeps.append(removed.keep)
                }
            }
            return retiredSerial
        }
        for keep in releasedKeeps {
            for r in keep {
                r.decrement()
            }
        }
        if runCallbacks {
            dispatchReadyCallbacks()
        }
        return done
    }

    private func dispatchReadyCallbacks() {
        while true {
            let next: (@Sendable () -> Void)? = lock.withLock {
                guard let idx = callbacks.firstIndex(where: { $0.afterSerial <= retiredSerial }) else {
                    return nil
                }
                return callbacks.remove(at: idx).body
            }
            guard let next else { return }
            next()
        }
    }
}

// MARK: - Shader IR, Derived Layout & Pipeline Scopes (`ed8e5d46b`, `c0111a857`, `c9a418d3e`)

public enum MetalShaderStage: String, Sendable, Equatable, Hashable {
    case vertex
    case fragment
    case compute
}

public struct MetalShaderEntryPoint: Sendable, Equatable, Hashable {
    public let name: String
    public let stage: MetalShaderStage
    public let bindGroups: [UInt32]
    public let immediateSize: UInt32

    public init(name: String, stage: MetalShaderStage, bindGroups: [UInt32] = [], immediateSize: UInt32 = 0) {
        self.name = name
        self.stage = stage
        self.bindGroups = bindGroups
        self.immediateSize = immediateSize
    }
}

/// Error payload for Metal shader parsing, layout derivation, and pipeline creation (`c0111a857`).
public struct MetalShaderError: Error, Sendable, Equatable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public init(stringLiteral value: String) {
        self.message = value
    }

    public var description: String { message }
}

/// Parsed or failed shader module IR (`metal::shader::Ir`, `c0111a857`).
public struct MetalShaderIR: Sendable, Equatable {
    public let label: String
    public let parsed: Result<[MetalShaderEntryPoint], MetalShaderError>

    public init(label: String, entryPoints: [MetalShaderEntryPoint]) {
        self.label = label
        self.parsed = .success(entryPoints)
    }

    public init(label: String, parseError: String) {
        self.label = label
        self.parsed = .failure(MetalShaderError(parseError))
    }

    public func resolveEntry(stage: MetalShaderStage, named entry: String?) -> Result<MetalShaderEntryPoint, MetalShaderError> {
        switch parsed {
        case .failure(let err):
            return .failure(MetalShaderError("\(label): \(err.message)"))
        case .success(let points):
            if let entry {
                if let match = points.first(where: { $0.stage == stage && $0.name == entry }) {
                    return .success(match)
                }
                return .failure(MetalShaderError("\(label): entry point '\(entry)' not found for stage \(stage.rawValue)"))
            }
            let matching = points.filter { $0.stage == stage }
            if matching.count == 1, let only = matching.first {
                return .success(only)
            }
            return .failure(MetalShaderError("\(label): no unique entry point for stage \(stage.rawValue)"))
        }
    }
}

/// Pipeline layout metadata (`metal::layout::LayoutRaw`, `c0111a857`).
public struct MetalPipelineLayoutDesc: Sendable, Equatable {
    public let groupCount: Int
    public let immediateSize: UInt32

    public static let empty = MetalPipelineLayoutDesc(groupCount: 0, immediateSize: 0)

    public init(groupCount: Int, immediateSize: UInt32 = 0) {
        self.groupCount = max(groupCount, 0)
        self.immediateSize = immediateSize
    }
}

/// Derives a pipeline layout from shader stages without trapping when parsing fails or an entry point is missing (`c0111a857`).
public enum MetalDerivedLayout {
    public struct StageUse: Sendable, Equatable {
        public let module: MetalShaderIR
        public let entry: String?
        public let stage: MetalShaderStage

        public init(module: MetalShaderIR, entry: String?, stage: MetalShaderStage) {
            self.module = module
            self.entry = entry
            self.stage = stage
        }
    }

    public static func derive(label: String, uses: [StageUse]) -> Result<MetalPipelineLayoutDesc, MetalShaderError> {
        var maxGroup: Int = -1
        var immediates: UInt32 = 0
        for use in uses {
            switch use.module.resolveEntry(stage: use.stage, named: use.entry) {
            case .failure(let err):
                return .failure(MetalShaderError("\(label): \(err.message)"))
            case .success(let ep):
                for g in ep.bindGroups {
                    maxGroup = max(maxGroup, Int(g))
                }
                immediates = max(immediates, ep.immediateSize)
            }
        }
        return .success(MetalPipelineLayoutDesc(groupCount: maxGroup + 1, immediateSize: immediates))
    }
}

/// Depth-clip mode matching `MTLDepthClipMode`.
public enum MetalDepthClipSetting: Sendable, Equatable {
    case clip
    case clamp
}

/// Compute pipeline handle whose `isValid == false` when creation failed inside an error scope (`ed8e5d46b`, `c0111a857`).
public struct MetalComputePipelineHandle: Sendable, Equatable {
    public let id: UInt64
    public let label: String
    public let isValid: Bool
    public let layout: MetalPipelineLayoutDesc

    public init(id: UInt64, label: String, isValid: Bool, layout: MetalPipelineLayoutDesc) {
        self.id = id
        self.label = label
        self.isValid = isValid
        self.layout = layout
    }
}

/// Render pipeline handle whose `isValid == false` when creation failed inside an error scope (`c0111a857`, `c9a418d3e`).
public struct MetalRenderPipelineHandle: Sendable, Equatable {
    public let id: UInt64
    public let label: String
    public let isValid: Bool
    public let layout: MetalPipelineLayoutDesc
    public let hasDepthStencil: Bool
    public let depthClip: MetalDepthClipSetting

    public init(
        id: UInt64,
        label: String,
        isValid: Bool,
        layout: MetalPipelineLayoutDesc,
        hasDepthStencil: Bool = false,
        depthClip: MetalDepthClipSetting = .clip
    ) {
        self.id = id
        self.label = label
        self.isValid = isValid
        self.layout = layout
        self.hasDepthStencil = hasDepthStencil
        self.depthClip = depthClip
    }
}

/// Creates compute & render pipeline handles, capturing layout-derivation and compile failures
/// into the active `GpuErrorScopeStack` instead of trapping (`ed8e5d46b`, `c0111a857`).
public final class MetalPipelineFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var nextId: UInt64 = 1

    public init() {}

    private func allocateId() -> UInt64 {
        lock.withLock {
            let id = nextId
            nextId &+= 1
            return id
        }
    }

    /// Creates a compute pipeline handle; captures failures into `scopes` (`.internal` then `.validation`).
    /// Returns `.failure` only if no matching error scope was active.
    public func createComputePipeline(
        label: String = "compute pipeline",
        layout: MetalPipelineLayoutDesc? = nil,
        module: MetalShaderIR,
        entryPoint: String? = nil,
        scopes: GpuErrorScopeStack,
        compileBackend: ((MetalShaderEntryPoint, MetalPipelineLayoutDesc) -> Result<Void, MetalShaderError>)? = nil
    ) -> Result<MetalComputePipelineHandle, MetalShaderError> {
        let resolvedLayout: Result<MetalPipelineLayoutDesc, MetalShaderError>
        if let layout {
            resolvedLayout = .success(layout)
        } else {
            resolvedLayout = MetalDerivedLayout.derive(
                label: label,
                uses: [MetalDerivedLayout.StageUse(module: module, entry: entryPoint, stage: .compute)]
            )
        }
        let built: Result<MetalPipelineLayoutDesc, MetalShaderError> = resolvedLayout.flatMap { lay in
            module.resolveEntry(stage: .compute, named: entryPoint).flatMap { ep in
                if let compileBackend {
                    return compileBackend(ep, lay).map { lay }
                }
                return .success(lay)
            }
        }
        switch built {
        case .success(let finalLayout):
            return .success(MetalComputePipelineHandle(
                id: allocateId(),
                label: label,
                isValid: true,
                layout: finalLayout
            ))
        case .failure(let error):
            let msg = error.message.hasPrefix("\(label):") ? error.message : "\(label): \(error.message)"
            if scopes.capture(.internal, message: msg) || scopes.capture(.validation, message: msg) {
                return .success(MetalComputePipelineHandle(
                    id: allocateId(),
                    label: label,
                    isValid: false,
                    layout: .empty
                ))
            }
            return .failure(MetalShaderError(msg))
        }
    }

    /// Creates a render pipeline handle; captures layout-derivation and compile failures into `scopes`.
    public func createRenderPipeline(
        label: String = "pipeline",
        layout: MetalPipelineLayoutDesc? = nil,
        vertex: MetalShaderIR,
        vertexEntry: String? = nil,
        fragment: (module: MetalShaderIR, entry: String?)? = nil,
        hasDepthStencil: Bool = false,
        depthClip: MetalDepthClipSetting = .clip,
        scopes: GpuErrorScopeStack,
        compileBackend: ((MetalPipelineLayoutDesc) -> Result<Void, MetalShaderError>)? = nil
    ) -> Result<MetalRenderPipelineHandle, MetalShaderError> {
        let resolvedLayout: Result<MetalPipelineLayoutDesc, MetalShaderError>
        if let layout {
            resolvedLayout = .success(layout)
        } else {
            var uses = [MetalDerivedLayout.StageUse(module: vertex, entry: vertexEntry, stage: .vertex)]
            if let fragment {
                uses.append(MetalDerivedLayout.StageUse(module: fragment.module, entry: fragment.entry, stage: .fragment))
            }
            resolvedLayout = MetalDerivedLayout.derive(label: label, uses: uses)
        }
        let built: Result<MetalPipelineLayoutDesc, MetalShaderError> = resolvedLayout.flatMap { lay in
            vertex.resolveEntry(stage: .vertex, named: vertexEntry).flatMap { _ in
                if let fragment {
                    return fragment.module.resolveEntry(stage: .fragment, named: fragment.entry).map { _ in lay }
                }
                return .success(lay)
            }.flatMap { validLay in
                if let compileBackend {
                    return compileBackend(validLay).map { validLay }
                }
                return .success(validLay)
            }
        }
        switch built {
        case .success(let finalLayout):
            return .success(MetalRenderPipelineHandle(
                id: allocateId(),
                label: label,
                isValid: true,
                layout: finalLayout,
                hasDepthStencil: hasDepthStencil,
                depthClip: depthClip
            ))
        case .failure(let error):
            let msg = error.message.hasPrefix("\(label):") ? error.message : "\(label): \(error.message)"
            if scopes.capture(.internal, message: msg) || scopes.capture(.validation, message: msg) {
                return .success(MetalRenderPipelineHandle(
                    id: allocateId(),
                    label: label,
                    isValid: false,
                    layout: .empty,
                    hasDepthStencil: false,
                    depthClip: .clip
                ))
            }
            return .failure(MetalShaderError(msg))
        }
    }
}

// MARK: - Default Depth-Stencil Cache (`c9a418d3e`, `metal/device.rs`)

#if canImport(Metal)
/// Lazily caches a single default `MTLDepthStencilState` (compare `.always`, writes off,
/// stencil off) per `MTLDevice` so render passes never pass `nil` to `setDepthStencilState(_:)`
/// (`c9a418d3e`, `#2931`).
public final class MetalDefaultDepthStencilCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedDeviceId: ObjectIdentifier?
    private var cached: MTLDepthStencilState?

    public init() {}

    public func state(for device: MTLDevice) -> MTLDepthStencilState? {
        let devId = ObjectIdentifier(device)
        return lock.withLock {
            if cachedDeviceId == devId, let existing = cached { return existing }
            let desc = MTLDepthStencilDescriptor()
            let created = device.makeDepthStencilState(descriptor: desc)
            cachedDeviceId = devId
            cached = created
            return created
        }
    }
}
#endif

// MARK: - Compute & Render Pass State (`ed8e5d46b`, `c0111a857`, `c9a418d3e`)

/// Compute pass state tracking immediates bounds (4 KB) and skipping dispatches after a failed pipeline (`ed8e5d46b`).
public struct MetalComputePassState: Sendable {
    /// Maximum immediates buffer size (`MAX_IMMEDIATE_SIZE = 4 * 1024`, `ed8e5d46b`).
    public static let maxImmediateSize: Int = 4 * 1024

    public private(set) var currentPipeline: MetalComputePipelineHandle?
    public private(set) var immediates: [UInt8] = []
    public private(set) var immediatesDirty: Bool = false
    public private(set) var dispatchCount: Int = 0

    public init() {}

    public mutating func setPipeline(_ pipeline: MetalComputePipelineHandle) {
        if currentPipeline?.id == pipeline.id { return }
        guard pipeline.isValid else {
            currentPipeline = nil
            return
        }
        if currentPipeline?.layout != pipeline.layout {
            immediates = [UInt8](repeating: 0, count: Int(pipeline.layout.immediateSize))
            immediatesDirty = true
        }
        currentPipeline = pipeline
    }

    /// Writes immediate bytes; ignores writes past `maxImmediateSize` (4 KB) without trapping (`ed8e5d46b`).
    @discardableResult
    public mutating func setImmediates(offset: UInt32, data: [UInt8]) -> Bool {
        let at = Int(offset)
        let (end, ov) = at.addingReportingOverflow(data.count)
        guard !ov, end <= Self.maxImmediateSize else { return false }
        if immediates.count < end {
            immediates.append(contentsOf: repeatElement(0, count: end - immediates.count))
        }
        immediates.replaceSubrange(at..<end, with: data)
        immediatesDirty = true
        return true
    }

    /// Returns the bytes flushed to Metal, clamped to the bound pipeline layout's declared `immediateSize` (`ed8e5d46b`).
    public mutating func flushImmediates() -> [UInt8]? {
        guard let pipeline = currentPipeline else { return nil }
        let wasDirty = immediatesDirty
        immediatesDirty = false
        let limit = min(immediates.count, Int(pipeline.layout.immediateSize))
        guard wasDirty, limit > 0 else { return nil }
        return Array(immediates[0..<limit])
    }

    /// Dispatches workgroups only when a valid compute pipeline is currently bound (`ed8e5d46b`).
    @discardableResult
    public mutating func dispatchWorkgroups(x: UInt32, y: UInt32, z: UInt32) -> Bool {
        guard currentPipeline != nil, x > 0, y > 0, z > 0 else { return false }
        _ = flushImmediates()
        dispatchCount += 1
        return true
    }
}

/// Render pass state enforcing failed-pipeline unbinding, 4 KB immediates bounds, and cached
/// non-nil default depth-stencil resets (`ed8e5d46b`, `c0111a857`, `c9a418d3e`).
public struct MetalRenderPassState: Sendable {
    public static let maxImmediateSize: Int = 4 * 1024

    public enum DepthStencilAction: Sendable, Equatable {
        case none
        case bindPipelineState
        case bindCachedDefault
    }

    public private(set) var currentPipeline: MetalRenderPipelineHandle?
    public private(set) var immediates: [UInt8] = []
    public private(set) var immediatesDirty: Bool = false
    public private(set) var drawCount: Int = 0
    public private(set) var depthStencilDefaultResetCount: Int = 0
    public private(set) var depthClipResetCount: Int = 0

    public init() {}

    /// Sets `pipeline`, unbinding any previously bound valid pipeline if `pipeline` failed in an
    /// error scope (`c0111a857`) and returning whether the encoder should bind the pipeline's depth-stencil
    /// state, reset to the cached default `MTLDepthStencilState` (NEVER `nil`), or do nothing (`c9a418d3e`).
    @discardableResult
    public mutating func setPipeline(_ pipeline: MetalRenderPipelineHandle) -> DepthStencilAction {
        if currentPipeline?.id == pipeline.id { return .none }
        guard pipeline.isValid else {
            if let prev = currentPipeline {
                currentPipeline = nil
                var action: DepthStencilAction = .none
                if prev.hasDepthStencil {
                    depthStencilDefaultResetCount += 1
                    action = .bindCachedDefault
                }
                if prev.depthClip != .clip {
                    depthClipResetCount += 1
                }
                return action
            }
            return .none
        }

        let prev = currentPipeline
        if prev?.layout != pipeline.layout {
            immediates = [UInt8](repeating: 0, count: Int(pipeline.layout.immediateSize))
            immediatesDirty = true
        }
        let action: DepthStencilAction
        if pipeline.hasDepthStencil {
            action = .bindPipelineState
        } else if prev?.hasDepthStencil == true {
            depthStencilDefaultResetCount += 1
            action = .bindCachedDefault
        } else {
            action = .none
        }
        if (prev?.depthClip ?? .clip) != pipeline.depthClip && pipeline.depthClip == .clip {
            depthClipResetCount += 1
        }
        currentPipeline = pipeline
        return action
    }

    #if canImport(Metal)
    /// Applies `setPipeline(_:)` directly to an `MTLRenderCommandEncoder`, resetting depth-stencil
    /// state ONLY when needed using `defaultDepthStencilCache` (never `setDepthStencilState(nil)`) (`c9a418d3e`).
    @discardableResult
    public mutating func applyPipeline(
        _ pipeline: MetalRenderPipelineHandle,
        renderState: MTLRenderPipelineState?,
        depthStencilState: MTLDepthStencilState?,
        depthBias: (constant: Float, slopeScale: Float, clamp: Float) = (0, 0, 0),
        encoder: MTLRenderCommandEncoder,
        device: MTLDevice,
        defaultDepthStencilCache: MetalDefaultDepthStencilCache
    ) -> DepthStencilAction {
        let prevClip = currentPipeline?.depthClip ?? .clip
        let action = setPipeline(pipeline)
        switch action {
        case .bindCachedDefault:
            if let defaultState = defaultDepthStencilCache.state(for: device) {
                encoder.setDepthStencilState(defaultState)
            }
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        case .bindPipelineState:
            if let ds = depthStencilState {
                encoder.setDepthStencilState(ds)
                encoder.setDepthBias(depthBias.constant, slopeScale: depthBias.slopeScale, clamp: depthBias.clamp)
            }
        case .none:
            break
        }
        if !pipeline.isValid {
            if prevClip != .clip {
                encoder.setDepthClipMode(.clip)
            }
            return action
        }
        if let renderState {
            encoder.setRenderPipelineState(renderState)
        }
        if prevClip != pipeline.depthClip {
            encoder.setDepthClipMode(pipeline.depthClip == .clip ? .clip : .clamp)
        }
        return action
    }
    #endif

    /// Writes immediate bytes; ignores writes past `maxImmediateSize` (4 KB) (`ed8e5d46b`).
    @discardableResult
    public mutating func setImmediates(offset: UInt32, data: [UInt8]) -> Bool {
        let at = Int(offset)
        let (end, ov) = at.addingReportingOverflow(data.count)
        guard !ov, end <= Self.maxImmediateSize else { return false }
        if immediates.count < end {
            immediates.append(contentsOf: repeatElement(0, count: end - immediates.count))
        }
        immediates.replaceSubrange(at..<end, with: data)
        immediatesDirty = true
        return true
    }

    /// Returns the bytes flushed to Metal, clamped to the bound pipeline layout's declared `immediateSize` (`ed8e5d46b`).
    public mutating func flushImmediates() -> [UInt8]? {
        guard let pipeline = currentPipeline else { return nil }
        let wasDirty = immediatesDirty
        immediatesDirty = false
        let limit = min(immediates.count, Int(pipeline.layout.immediateSize))
        guard wasDirty, limit > 0 else { return nil }
        return Array(immediates[0..<limit])
    }

    /// Records a draw only when a valid render pipeline is currently bound (`c0111a857`).
    @discardableResult
    public mutating func draw(vertexCount: Int, instanceCount: Int = 1) -> Bool {
        guard currentPipeline != nil, vertexCount > 0, instanceCount > 0 else { return false }
        _ = flushImmediates()
        drawCount += 1
        return true
    }
}
