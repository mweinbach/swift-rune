import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

// MARK: - Per-Thread GPU Error Scopes (`crates/rune-gpu/src/metal/device.rs`, `health.rs`)

/// Error scope filter matching `wgpu::ErrorFilter`.
public enum GpuErrorFilter: String, Sendable, Equatable, Hashable, Codable {
    case validation
    case outOfMemory
    case `internal`
}

/// Captured GPU error matching `wgpu::Error`.
public enum GpuCapturedError: Error, Sendable, Equatable, CustomStringConvertible {
    case validation(String)
    case outOfMemory(String)
    case `internal`(String)

    public var filter: GpuErrorFilter {
        switch self {
        case .validation: return .validation
        case .outOfMemory: return .outOfMemory
        case .internal: return .internal
        }
    }

    public var description: String {
        switch self {
        case let .validation(msg): return "Validation Error: \(msg)"
        case let .outOfMemory(msg): return "Out of Memory: \(msg)"
        case let .internal(msg): return "Internal Error: \(msg)"
        }
    }
}

/// Opaque LIFO guard token returned by `GpuErrorScopeStack.push(_:)`.
public struct GpuErrorScopeToken: Sendable, Equatable, Hashable {
    public let id: UInt32
    internal let threadId: ObjectIdentifier
}

/// All errors captured during one synchronous GPU operation.
public struct GpuScopeErrors: Sendable, Equatable {
    public let memory: GpuCapturedError?
    public let `internal`: GpuCapturedError?
    public let validation: GpuCapturedError?
}

/// Thread-scoped LIFO GPU error scope stack (`metal::device::ErrorScopes`).
///
/// Background pipeline compilation threads push and pop their own scopes without colliding
/// with UI-thread scopes.
public final class GpuErrorScopeStack: @unchecked Sendable {
    private struct Entry {
        let id: UInt32
        let threadId: ObjectIdentifier
        let filter: GpuErrorFilter
        var error: GpuCapturedError?
    }

    private let lock = NSLock()
    private var nextId: UInt32 = 1
    private var stack: [Entry] = []
    private var uncaptured: (@Sendable (GpuCapturedError) -> Void)?

    public init() {}

    /// Replace the device's callback without invoking or releasing application
    /// closures under the scope lock. Scopes are local to the calling thread.
    public func setUncapturedErrorHandler(_ handler: (@Sendable (GpuCapturedError) -> Void)?) {
        let old = lock.withLock {
            let old = uncaptured
            uncaptured = handler
            return old
        }
        withExtendedLifetime(old) {}
    }

    public var depth: Int {
        lock.withLock { stack.count }
    }

    private final class ScopeThreadToken: Sendable {}
    private static let scopeThreadTokenKey = "rune.gpu.errorScopeThreadToken"

    private static func currentThreadId() -> ObjectIdentifier {
        if let existing = RuneExecutionContext.locals[scopeThreadTokenKey] as? ScopeThreadToken {
            return ObjectIdentifier(existing)
        }
        let created = ScopeThreadToken()
        RuneExecutionContext.locals[scopeThreadTokenKey] = created
        return ObjectIdentifier(created)
    }

    /// Pushes an error scope for the current thread.
    public func push(_ filter: GpuErrorFilter) -> GpuErrorScopeToken {
        let tid = Self.currentThreadId()
        return lock.withLock {
            let id = nextId
            nextId &+= 1
            if nextId == 0 { nextId = 1 }
            stack.append(Entry(id: id, threadId: tid, filter: filter, error: nil))
            return GpuErrorScopeToken(id: id, threadId: tid)
        }
    }

    /// Pops the error scope identified by `token`, returning the first error captured in it.
    public func pop(_ token: GpuErrorScopeToken) -> GpuCapturedError? {
        lock.withLock {
            guard let idx = stack.lastIndex(where: { $0.id == token.id && $0.threadId == token.threadId }) else {
                return nil
            }
            return stack.remove(at: idx).error
        }
    }

    /// Records an error into the current thread's innermost matching error scope.
    /// Returns `true` when captured; `false` when no matching scope is active on this thread.
    @discardableResult
    public func capture(_ filter: GpuErrorFilter, message: String) -> Bool {
        let tid = Self.currentThreadId()
        return lock.withLock {
            guard let idx = stack.lastIndex(where: { $0.threadId == tid && $0.filter == filter }) else {
                return false
            }
            if stack[idx].error == nil {
                switch filter {
                case .validation: stack[idx].error = .validation(message)
                case .outOfMemory: stack[idx].error = .outOfMemory(message)
                case .internal: stack[idx].error = .internal(message)
                }
            }
            return true
        }
    }

    /// Deliver a backend error to the closest matching scope first.
    /// An unhandled failure remains a thrown Swift error at its call site.
    @discardableResult
    public func report(_ filter: GpuErrorFilter, message: String) -> Bool {
        if capture(filter, message: message) { return true }
        guard let callback = lock.withLock({ uncaptured }) else { return false }
        switch filter {
        case .validation: callback(.validation(message))
        case .outOfMemory: callback(.outOfMemory(message))
        case .internal: callback(.internal(message))
        }
        return true
    }

    /// Omit an invalid operation after its failure was observed. A nil value
    /// cannot be mistaken for a valid allocated resource or submitted draw.
    public func checked<Value>(_ label: String, _ operation: () throws -> Value) throws -> Value? {
        do {
            return try operation()
        } catch {
            let filter: GpuErrorFilter
            let detail: String
            switch error {
            case let failure as GpuCapturedError:
                filter = failure.filter
                switch failure {
                case let .validation(message), let .internal(message), let .outOfMemory(message): detail = message
                }
            case let failure as GpuValidationError:
                filter = .validation
                detail = failure.message
            case let failure as MetalShaderError:
                if failure.kind == .compiler, capture(.internal, message: "\(label): \(failure.message)") { return nil }
                filter = .validation
                detail = failure.message
            case is MetalWriteCheck.WriteError:
                filter = .validation
                detail = String(describing: error)
            default: throw error
            }
            let message = label.isEmpty || detail.hasPrefix(label + ":") ? detail : "\(label): \(detail)"
            if report(filter, message: message) { return nil }
            throw error
        }
    }

    /// Push validation, allocation, then internal scopes. Every scope is
    /// popped in reverse order, even if an inner scope returned an error
    /// or the operation threw a Swift error.
    public func withErrorScopes<R>(_ body: () throws -> R) rethrows -> (result: R, errors: GpuScopeErrors) {
        let validation = push(.validation)
        let memory = push(.outOfMemory)
        let internalScope = push(.internal)
        func finish() -> GpuScopeErrors {
            let internalError = pop(internalScope)
            let memoryError = pop(memory)
            let validationError = pop(validation)
            return GpuScopeErrors(memory: memoryError, internal: internalError, validation: validationError)
        }
        do {
            let result = try body()
            return (result, finish())
        } catch {
            _ = finish()
            throw error
        }
    }

    /// Preserves the Swift API's first-error preference for existing callers.
    public func withAllScopes<R>(_ body: () -> R) -> (result: R, error: GpuCapturedError?) {
        let (result, errors) = withErrorScopes(body)
        return (result, errors.validation ?? errors.internal ?? errors.memory)
    }
}

// MARK: - Device Loss Tracking (`crates/rune-gpu/src/metal/device.rs`, `submit.rs`)

/// Reason a GPU device was lost (`wgpu::DeviceLostReason`).
public enum GpuDeviceLostReason: String, Sendable, Equatable, Hashable, Codable {
    case unknown
    case destroyed
}

/// Tracks single-fire device loss with ordered callback dispatch (loss ahead of pending work-done
/// callbacks), matching `metal::device::Lost`.
public final class MetalDeviceLostState: @unchecked Sendable {
    private let lock = NSLock()
    private var reason: GpuDeviceLostReason = .unknown
    private var message: String?
    private var callback: (@Sendable (GpuDeviceLostReason, String) -> Void)?
    private var pendingWorkDone: [@Sendable () -> Void] = []

    public init() {}

    public var isLost: Bool {
        lock.withLock { message != nil }
    }

    public var lossInfo: (reason: GpuDeviceLostReason, message: String)? {
        lock.withLock {
            guard let message else { return nil }
            return (reason, message)
        }
    }

    /// Registers a callback to fire when the device is lost; fires immediately if already lost.
    public func setCallback(_ cb: @escaping @Sendable (GpuDeviceLostReason, String) -> Void) {
        var retired: (@Sendable (GpuDeviceLostReason, String) -> Void)?
        let immediate: (GpuDeviceLostReason, String)? = lock.withLock {
            if let message {
                return (reason, message)
            }
            retired = callback
            callback = cb
            return nil
        }
        withExtendedLifetime(retired) {}
        if let immediate {
            cb(immediate.0, immediate.1)
        }
    }

    /// Enqueues a submitted-work-done callback.
    public func enqueueWorkDone(_ cb: @escaping @Sendable () -> Void) {
        let alreadyLost: Bool = lock.withLock {
            if message != nil { return true }
            pendingWorkDone.append(cb)
            return false
        }
        if alreadyLost {
            cb()
        }
    }

    /// Marks the device lost once, firing the device-lost callback ahead of any pending work-done
    /// callbacks.
    public func markLost(reason: GpuDeviceLostReason, message: String) {
        let toRun: ((@Sendable (GpuDeviceLostReason, String) -> Void)?, [@Sendable () -> Void]) = lock.withLock {
            guard self.message == nil else { return (nil, []) }
            self.reason = reason
            self.message = message
            let cb = self.callback
            self.callback = nil
            let work = self.pendingWorkDone
            self.pendingWorkDone.removeAll()
            return (cb, work)
        }
        toRun.0?(reason, message)
        for work in toRun.1 {
            work()
        }
    }

    /// Explicitly destroys the device (`Device::destroy`), firing loss with `.destroyed`.
    public func destroy(message: String = "Device destroyed") {
        markLost(reason: .destroyed, message: message)
    }
}

// MARK: - Texture & Buffer Copy Validation (`crates/rune-gpu/src/metal/write_check.rs`)

/// Portable texture usage bitset matching `wgpu::TextureUsages`.
public struct GpuTextureUsage: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let copySrc = GpuTextureUsage(rawValue: 1 << 0)
    public static let copyDst = GpuTextureUsage(rawValue: 1 << 1)
    public static let textureBinding = GpuTextureUsage(rawValue: 1 << 2)
    public static let storageBinding = GpuTextureUsage(rawValue: 1 << 3)
    public static let renderAttachment = GpuTextureUsage(rawValue: 1 << 4)
    public static let transientAttachment = GpuTextureUsage(rawValue: 1 << 5)
}

public enum GpuTextureDimension: Sendable, Equatable, Hashable {
    case d1
    case d2
    case d3
}

public enum GpuTextureAspect: Sendable, Equatable, Hashable {
    case all
    case depthOnly
    case stencilOnly
    case plane0
    case plane1
    case plane2
}

public struct GpuOrigin3D: Sendable, Equatable, Hashable {
    public var x: UInt32
    public var y: UInt32
    public var z: UInt32
    public init(x: UInt32 = 0, y: UInt32 = 0, z: UInt32 = 0) {
        self.x = x; self.y = y; self.z = z
    }
    public static let zero = GpuOrigin3D()
}

public struct GpuExtent3D: Sendable, Equatable, Hashable {
    public var width: UInt32
    public var height: UInt32
    public var depthOrArrayLayers: UInt32
    public init(width: UInt32, height: UInt32, depthOrArrayLayers: UInt32 = 1) {
        self.width = width; self.height = height; self.depthOrArrayLayers = depthOrArrayLayers
    }
}

public struct GpuTexelCopyLayout: Sendable, Equatable, Hashable {
    public var offset: UInt64
    public var bytesPerRow: UInt32?
    public var rowsPerImage: UInt32?
    public init(offset: UInt64 = 0, bytesPerRow: UInt32? = nil, rowsPerImage: UInt32? = nil) {
        self.offset = offset; self.bytesPerRow = bytesPerRow; self.rowsPerImage = rowsPerImage
    }
}

/// Complete port of `crates/rune-gpu/src/metal/write_check.rs`.
public enum MetalWriteCheck {
    public static let copyBytesPerRowAlignment: UInt32 = 256
    public static let copyBufferAlignment: UInt64 = 4
    public static let queryResolveBufferAlignment: UInt64 = 256
    public static let querySize: UInt64 = 8

    public struct Target: Sendable, Equatable {
        public var format: GpuTextureFormat
        public var dimension: GpuTextureDimension
        public var size: GpuExtent3D
        public var mips: UInt32
        public var samples: UInt32
        /// Physical storage may be BGR10_XR while the shader sees RGBA16Float.
        public var compactXr: Bool

        public func blockCopySize(aspect: GpuTextureAspect = .all) -> UInt32? {
            guard compactXr else { return format.blockCopySize(aspect: aspect) }
            guard format == .rgba16Float, aspect == .all, dimension == .d2, samples == 1 else { return nil }
            return 4
        }

        public init(
            format: GpuTextureFormat,
            dimension: GpuTextureDimension = .d2,
            size: GpuExtent3D,
            mips: UInt32 = 1,
            samples: UInt32 = 1,
            compactXr: Bool = false
        ) {
            self.compactXr = compactXr
            self.format = format
            self.dimension = dimension
            self.size = size
            self.mips = mips
            self.samples = samples
        }
    }

    public struct Place: Sendable, Equatable {
        public var target: Target
        public var usage: GpuTextureUsage
        public var mip: UInt32
        public var aspect: GpuTextureAspect
        public var origin: GpuOrigin3D

        public init(
            target: Target,
            usage: GpuTextureUsage,
            mip: UInt32 = 0,
            aspect: GpuTextureAspect = .all,
            origin: GpuOrigin3D = .zero
        ) {
            self.target = target
            self.usage = usage
            self.mip = mip
            self.aspect = aspect
            self.origin = origin
        }
    }

    public struct BufferSide: Sendable, Equatable {
        public var size: UInt64
        public var usage: GpuBufferUsage

        public init(size: UInt64, usage: GpuBufferUsage) {
            self.size = size
            self.usage = usage
        }
    }

    public enum Direction: Sendable, Equatable {
        case bufferToTexture
        case textureToBuffer
    }

    public struct Span: Sendable, Equatable {
        public let offset: Int
        public let end: Int
        public let row: Int
        public let image: Int

        public static func packed(len: Int, row: Int, image: Int) -> Span {
            Span(offset: 0, end: len, row: row, image: image)
        }

        public var bytes: Range<Int> { offset..<end }
        public var rebased: Span { Span(offset: 0, end: end - offset, row: row, image: image) }
    }

    public enum WriteError: Error, Sendable, Equatable {
        case format
        case multisampled
        case mip
        case outOfBounds
        case unaligned
        case bytesPerRow
        case rowsPerImage
        case dataTooShort
        case overflow
        case aspect
        case depthStencil
        case partialCopy
        case unalignedOffset
        case unalignedBytesPerRow
        case unspecifiedBytesPerRow
        case unspecifiedRowsPerImage
        case unalignedBuffer
        case usage
        case sameBuffer
        case sameSubresource
        case formats
        case partialAspect
        case samples
        case unalignedResolve
        case queryRange
    }

    /// Checks whether a write covers the entire `(width, height)` of a mip level (`encode::is_full_mip`).
    public static func isFullMip(target: Target, mip: UInt32, origin: GpuOrigin3D, size: GpuExtent3D) -> Bool {
        let w = mip < 32 ? max(target.size.width >> mip, 1) : 1
        let h = mip < 32 ? max(target.size.height >> mip, 1) : 1
        return origin.x == 0 && origin.y == 0 && size.width >= w && size.height >= h
    }

    public static func checkWrite(
        place: Place,
        size: GpuExtent3D,
        layout: GpuTexelCopyLayout,
        dataLength: Int
    ) -> Result<Span?, WriteError> {
        let target = place.target
        let aspect = place.aspect
        guard place.usage.contains(.copyDst) else { return .failure(.usage) }
        if case let .failure(err) = checkRegion(target: target, mip: place.mip, at: place.origin, size: size, whole: wholeOnly(target)) {
            return .failure(err)
        }
        guard target.format.hasAspect(aspect) else { return .failure(.aspect) }
        guard depthStencilCopyable(target.format, aspect: aspect, direction: .bufferToTexture) else { return .failure(.depthStencil) }
        guard target.samples <= 1 else { return .failure(.multisampled) }
        guard let block = target.blockCopySize(aspect: aspect) else { return .failure(.format) }
        switch linear(format: target.format, block: block, layout: layout, size: size, length: UInt64(max(0, dataLength))) {
        case let .success(span):
            return .success(isEmpty(size) ? nil : span)
        case let .failure(err):
            return .failure(err)
        }
    }

    public static func checkTexelCopy(
        place: Place,
        direction: Direction,
        buffer: BufferSide,
        layout: GpuTexelCopyLayout,
        size: GpuExtent3D
    ) -> Result<Span?, WriteError> {
        let format = place.target.format
        let aspect = place.aspect
        if case let .failure(err) = checkRegion(target: place.target, mip: place.mip, at: place.origin, size: size, whole: wholeOnly(place.target)) {
            return .failure(err)
        }
        guard format.hasAspect(aspect) else { return .failure(.aspect) }
        let (texUsage, bufUsage): (GpuTextureUsage, GpuBufferUsage) = direction == .bufferToTexture
            ? (.copyDst, .copySrc)
            : (.copySrc, .copyDst)
        guard place.usage.contains(texUsage), buffer.usage.contains(bufUsage) else { return .failure(.usage) }
        guard depthStencilCopyable(format, aspect: aspect, direction: direction) else { return .failure(.depthStencil) }
        guard place.target.samples == 1 else { return .failure(.multisampled) }
        guard let block = place.target.blockCopySize(aspect: aspect) else { return .failure(.format) }
        let offsetAlignment: UInt64 = format.isDepthStencil ? 4 : UInt64(block)
        guard layout.offset % offsetAlignment == 0 else { return .failure(.unalignedOffset) }
        if let row = layout.bytesPerRow, row % copyBytesPerRowAlignment != 0 {
            return .failure(.unalignedBytesPerRow)
        }
        switch linear(format: format, block: block, layout: layout, size: size, length: buffer.size) {
        case let .success(span):
            return .success(isEmpty(size) ? nil : span)
        case let .failure(err):
            return .failure(err)
        }
    }

    public static func checkTextureCopy(
        src: Place,
        dst: Place,
        same: Bool,
        size: GpuExtent3D
    ) -> Result<Bool, WriteError> {
        guard src.target.compactXr == dst.target.compactXr,
              src.target.format.removingSrgbSuffix() == dst.target.format.removingSrgbSuffix() else {
            return .failure(.formats)
        }
        if case let .failure(err) = checkRegion(target: src.target, mip: src.mip, at: src.origin, size: size, whole: wholeOnly(src.target)) {
            return .failure(err)
        }
        if case let .failure(err) = checkRegion(target: dst.target, mip: dst.mip, at: dst.origin, size: size, whole: wholeOnly(dst.target)) {
            return .failure(err)
        }
        if same {
            let layers = src.target.dimension == .d2 ? size.depthOrArrayLayers : 1
            let dstEnd = dst.origin.z.addingReportingOverflow(layers).overflow ? UInt32.max : dst.origin.z + layers
            let srcEnd = src.origin.z.addingReportingOverflow(layers).overflow ? UInt32.max : src.origin.z + layers
            let apart = src.origin.z >= dstEnd || dst.origin.z >= srcEnd
            if !apart && src.mip == dst.mip {
                return .failure(.sameSubresource)
            }
        }
        for place in [src, dst] {
            guard place.target.format.hasAspect(place.aspect) else { return .failure(.aspect) }
            guard wholeAspect(place.target.format, aspect: place.aspect) else { return .failure(.partialAspect) }
        }
        guard src.target.samples == dst.target.samples else { return .failure(.samples) }
        guard src.usage.contains(.copySrc), dst.usage.contains(.copyDst) else { return .failure(.usage) }
        return .success(!isEmpty(size))
    }

    public static func checkBufferCopy(
        src: BufferSide,
        from: UInt64,
        dst: BufferSide,
        to: UInt64,
        size: UInt64?,
        same: Bool
    ) -> Result<UInt64, WriteError> {
        guard !same else { return .failure(.sameBuffer) }
        guard src.usage.contains(.copySrc), dst.usage.contains(.copyDst) else { return .failure(.usage) }
        guard from <= src.size else { return .failure(.outOfBounds) }
        let resolvedSize = size ?? (src.size - from)
        guard resolvedSize % copyBufferAlignment == 0,
              from % copyBufferAlignment == 0,
              to % copyBufferAlignment == 0
        else {
            return .failure(.unalignedBuffer)
        }
        guard resolvedSize <= src.size - from, to <= dst.size, resolvedSize <= dst.size - to else {
            return .failure(.outOfBounds)
        }
        return .success(resolvedSize)
    }

    public static func checkWriteBuffer(
        buffer: BufferSide, offset: UInt64, len: UInt64
    ) -> Result<Void, WriteError> {
        guard buffer.usage.contains(.copyDst) else { return .failure(.usage) }
        guard offset.isMultiple(of: copyBufferAlignment), len.isMultiple(of: copyBufferAlignment) else {
            return .failure(.unalignedBuffer)
        }
        guard offset <= buffer.size, len <= buffer.size - offset else { return .failure(.outOfBounds) }
        return .success(())
    }

    public static func checkClearBuffer(
        buffer: BufferSide,
        offset: UInt64,
        size: UInt64?
    ) -> Result<UInt64, WriteError> {
        guard buffer.usage.contains(.copyDst) else { return .failure(.usage) }
        guard offset % copyBufferAlignment == 0 else { return .failure(.unalignedBuffer) }
        let resolvedSize = size ?? (offset <= buffer.size ? buffer.size - offset : 0)
        guard resolvedSize % copyBufferAlignment == 0 else { return .failure(.unalignedBuffer) }
        let (end, overflow) = offset.addingReportingOverflow(resolvedSize)
        guard !overflow && end <= buffer.size else { return .failure(.outOfBounds) }
        return .success(resolvedSize)
    }

    public static func checkResolveQuerySet(
        queries: UInt32,
        first: UInt32,
        count: UInt32,
        destination: BufferSide,
        offset: UInt64
    ) -> Result<Void, WriteError> {
        guard offset % queryResolveBufferAlignment == 0 else { return .failure(.unalignedResolve) }
        guard destination.usage.contains(.queryResolve) else { return .failure(.usage) }
        guard UInt64(first) + UInt64(count) <= UInt64(queries) else { return .failure(.queryRange) }
        let bytes = UInt64(count) * querySize
        let (end, overflow) = offset.addingReportingOverflow(bytes)
        guard !overflow && end <= destination.size else { return .failure(.outOfBounds) }
        return .success(())
    }

    private static func isEmpty(_ size: GpuExtent3D) -> Bool {
        size.width == 0 || size.height == 0 || size.depthOrArrayLayers == 0
    }

    private static func wholeOnly(_ target: Target) -> Bool {
        target.format.isDepthStencil || target.samples > 1
    }

    private static func wholeAspect(_ format: GpuTextureFormat, aspect: GpuTextureAspect) -> Bool {
        switch aspect {
        case .all: return true
        case .depthOnly: return !format.hasStencilAspect
        case .stencilOnly: return !format.hasDepthAspect
        case .plane0, .plane1, .plane2: return false
        }
    }

    private static func depthStencilCopyable(_ format: GpuTextureFormat, aspect: GpuTextureAspect, direction: Direction) -> Bool {
        let depthOnly = aspect == .depthOnly
        switch direction {
        case .textureToBuffer:
            return !(format == .depth24Plus || (format == .depth24PlusStencil8 && depthOnly))
        case .bufferToTexture:
            return !(format == .depth24Plus || format == .depth32Float
                || ((format == .depth24PlusStencil8 || format == .depth32FloatStencil8) && depthOnly))
        }
    }

    private static func checkRegion(
        target: Target,
        mip: UInt32,
        at: GpuOrigin3D,
        size: GpuExtent3D,
        whole: Bool
    ) -> Result<Void, WriteError> {
        guard mip < target.mips else { return .failure(.mip) }
        let (bw32, bh32) = target.format.blockDimensions
        let bw = UInt64(bw32)
        let bh = UInt64(bh32)
        func level(_ n: UInt32) -> UInt64 {
            UInt64(mip < 32 ? max(n >> mip, 1) : 1)
        }
        func nextMultiple(_ value: UInt64, of multiple: UInt64) -> UInt64 {
            ((value + multiple - 1) / multiple) * multiple
        }
        let width = nextMultiple(level(target.size.width), of: bw)
        let height = nextMultiple(level(target.size.height), of: bh)
        let depth = target.dimension == .d3 ? level(target.size.depthOrArrayLayers) : UInt64(target.size.depthOrArrayLayers)
        let w = UInt64(size.width)
        let h = UInt64(size.height)
        let d = UInt64(size.depthOrArrayLayers)

        func fits(_ origin: UInt32, _ len: UInt64, _ extent: UInt64, _ requireWhole: Bool) -> Result<Void, WriteError> {
            if requireWhole && (origin != 0 || len != extent) { return .failure(.partialCopy) }
            if UInt64(origin) + len > extent { return .failure(.outOfBounds) }
            return .success(())
        }
        if case let .failure(err) = fits(at.x, w, width, whole) { return .failure(err) }
        if case let .failure(err) = fits(at.y, h, height, whole) { return .failure(err) }
        if case let .failure(err) = fits(at.z, d, depth, false) { return .failure(err) }
        guard UInt64(at.x) % bw == 0, UInt64(at.y) % bh == 0, w % bw == 0, h % bh == 0 else {
            return .failure(.unaligned)
        }
        return .success(())
    }

    private static func linear(
        format: GpuTextureFormat,
        block: UInt32,
        layout: GpuTexelCopyLayout,
        size: GpuExtent3D,
        length: UInt64
    ) -> Result<Span, WriteError> {
        let (bw32, bh32) = format.blockDimensions
        let bw = UInt64(bw32)
        let bh = UInt64(bh32)
        let widthBlocks = (UInt64(size.width) + bw - 1) / bw
        let heightBlocks = (UInt64(size.height) + bh - 1) / bh
        let layers = UInt64(size.depthOrArrayLayers)

        let (lastRow, lrOv) = widthBlocks.multipliedReportingOverflow(by: UInt64(block))
        guard !lrOv else { return .failure(.overflow) }

        let row: UInt64
        if let bpr = layout.bytesPerRow {
            guard UInt64(bpr) >= lastRow else { return .failure(.bytesPerRow) }
            row = UInt64(bpr)
        } else {
            row = lastRow
        }

        let rows: UInt64
        if let rpi = layout.rowsPerImage {
            guard UInt64(rpi) >= heightBlocks else { return .failure(.rowsPerImage) }
            rows = UInt64(rpi)
        } else {
            rows = heightBlocks
        }

        let lastImage: UInt64
        if heightBlocks > 0 {
            let (m, ov1) = (heightBlocks - 1).multipliedReportingOverflow(by: row)
            guard !ov1 else { return .failure(.overflow) }
            let (sum, ov2) = m.addingReportingOverflow(lastRow)
            guard !ov2 else { return .failure(.overflow) }
            lastImage = sum
        } else {
            lastImage = 0
        }

        let (image, imgOv) = row.multipliedReportingOverflow(by: rows)
        guard !imgOv else { return .failure(.overflow) }

        let need: UInt64
        if layers <= 1 {
            need = layers * lastImage
        } else {
            let (m, ov1) = (layers - 1).multipliedReportingOverflow(by: image)
            guard !ov1 else { return .failure(.overflow) }
            let (sum, ov2) = m.addingReportingOverflow(lastImage)
            guard !ov2 else { return .failure(.overflow) }
            need = sum
        }

        if layout.bytesPerRow == nil && (layers > 1 || heightBlocks > 1) {
            return .failure(.unspecifiedBytesPerRow)
        }
        if layout.rowsPerImage == nil && layers > 1 {
            return .failure(.unspecifiedRowsPerImage)
        }
        let (end, endOv) = layout.offset.addingReportingOverflow(need)
        guard !endOv else { return .failure(.overflow) }
        guard end <= length else { return .failure(.dataTooShort) }
        guard let offInt = Int(exactly: layout.offset),
              let endInt = Int(exactly: end),
              let rowInt = Int(exactly: row),
              let imgInt = Int(exactly: image)
        else {
            return .failure(.overflow)
        }
        return .success(Span(offset: offInt, end: endInt, row: rowInt, image: imgInt))
    }
}

// MARK: - Metal Device Capability & Direct Upload Helpers (`metal/device.rs`, `metal/encode.rs`)

#if canImport(Metal)
public enum MetalDeviceCapabilities {
    /// Checks whether a Metal device supports `MTLSharedEvent` (`#2730`).
    /// Older virtualized or legacy Metal drivers can return `nil` from `makeSharedEvent()`.
    public static func supportsSharedEvent(_ device: MTLDevice) -> Bool {
        device.makeSharedEvent() != nil
    }

    /// Checks whether a Metal device supports stage-boundary GPU counter sampling (`#2824`).
    public static func supportsStageBoundarySampling(_ device: MTLDevice) -> Bool {
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        if #available(macOS 11.0, iOS 14.0, tvOS 14.0, *) {
            return device.supportsCounterSampling(.atStageBoundary)
        }
        #endif
        return false
    }

    /// Checks whether a Metal device supports pass-boundary timestamp queries: requires BOTH
    /// stage-boundary counter sampling AND a `"timestamp"` counter set (`ed8e5d46b`).
    public static func supportsTimestampQueries(_ device: MTLDevice) -> Bool {
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        if #available(macOS 11.0, iOS 14.0, tvOS 14.0, *) {
            let stageBoundary = device.supportsCounterSampling(.atStageBoundary)
            let names = device.counterSets?.map(\.name) ?? []
            return MetalTimestampSupport.isSupported(stageBoundary: stageBoundary, counterSetNames: names)
        }
        #endif
        return false
    }

    /// Directly writes a rectangle into a CPU-accessible (`storageModeShared` / `managed`) Metal
    /// texture via `replace(region:mipmapLevel:slice:withBytes:bytesPerRow:bytesPerImage:)`
    /// (`metal::encode::replace_texture`, `#2414`).
    public static func replaceTextureRect(
        texture: MTLTexture,
        origin: MTLOrigin,
        size: MTLSize,
        mipmapLevel: Int = 0,
        slice: Int = 0,
        bytes: UnsafeRawPointer,
        bytesPerRow: Int,
        bytesPerImage: Int = 0
    ) {
        let region = MTLRegion(origin: origin, size: size)
        texture.replace(
            region: region,
            mipmapLevel: mipmapLevel,
            slice: slice,
            withBytes: bytes,
            bytesPerRow: bytesPerRow,
            bytesPerImage: bytesPerImage
        )
    }

    /// Bounds-checked in-place rectangle write into mip 0 of a shared Metal texture (`ed8e5d46b`).
    /// Returns `false` without asserting or writing when `format` has no single block size,
    /// `width == 0 || height == 0`, `data` is too short, or the rectangle extends past mip 0.
    @discardableResult
    public static func replaceTextureRect(
        texture: MTLTexture,
        format: GpuTextureFormat,
        x: UInt32,
        y: UInt32,
        width: UInt32,
        height: UInt32,
        data: [UInt8]
    ) -> Bool {
        guard width > 0, height > 0, let block = format.blockCopySize() else { return false }
        let (bw, _) = format.blockDimensions
        guard let rowBytes = UInt32(exactly: UInt64((width - 1) / bw + 1) * UInt64(block)) else { return false }
        do {
            try writeTexture(texture, format: format, usage: .copyDst, origin: .init(x: x, y: y),
                             size: .init(width: width, height: height),
                             layout: .init(bytesPerRow: rowBytes), data: data)
            return true
        } catch { return false }
    }

    /// Encodes a clear-only render pass to zero an uninitialized Private render-target subresource
    /// (`metal::encode::clear_subresource`, `#2690`).
    public static func clearSubresource(
        commandBuffer: MTLCommandBuffer,
        texture: MTLTexture,
        mip: Int = 0,
        slice: Int = 0
    ) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].level = mip
        pass.colorAttachments[0].slice = slice
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.endEncoding()
        }
    }
}
#endif
