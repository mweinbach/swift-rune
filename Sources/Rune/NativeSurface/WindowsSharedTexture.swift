#if os(Windows)
import CRuneWin32
#if canImport(CRuneGL)
import CRuneGL
#endif
import Foundation

/// A D3D11 or D3D12 texture on Rune's adapter. Use a named resource,
/// an NT handle or a borrowed COM resource. Publish completed frames or
/// provide a producer fence, and retain named resources through import.
public struct SharedTexture: Sendable {
    public let name: String
    public let width: UInt32
    public let height: UInt32
    private var recycle: FrameReleaseSlot?
    fileprivate var handle: WindowsSharedHandle?
    public private(set) var arraySliceIndex: UInt32 = 0
    public var size: (UInt32, UInt32) { (width, height) }
    public private(set) var producerFence: ProducerFence?
    public var hasProducerFence: Bool { producerFence != nil }
    public private(set) var format: SurfacePixelFormat = .bgra
    public private(set) var color: SurfaceColorInfo = .srgb
    public private(set) var hdrPeakNits: Float?
    fileprivate var release: (name: String, value: UInt64)?

    public static func named(_ name: String, width: UInt32, height: UInt32) -> Self {
        var result = Self(name: name, width: width, height: height)
        result.handle = WindowsSharedHandle.named(name)
        return result
    }

    internal static func fromHandle(_ handle: WindowsSharedHandle, size: (UInt32, UInt32),
                                    format: WindowsTextureFormat, slice: UInt32) -> Self {
        var result = Self.named("", width: size.0, height: size.1)
        result.handle = handle
        result.format = format.format()
        result.color = format.defaultColor
        result.arraySliceIndex = slice
        return result
    }

    /// Duplicate an NT handle borrowed from the producer.
    public static func fromNTHandle(borrowing handle: UnsafeMutableRawPointer?, width: UInt32,
                                    height: UInt32, format: SurfacePixelFormat) throws -> Self {
        try rawHandle(handle, take: false, size: (width, height), format: format)
    }

    /// On success Rune assumes ownership and closes the NT handle when the
    /// final view and GPU read have completed. A rejected handle stays yours.
    public static func fromNTHandle(_ handle: UnsafeMutableRawPointer?, width: UInt32,
                                    height: UInt32, format: SurfacePixelFormat) throws -> Self {
        try fromRawNTHandle(handle, width: width, height: height, format: format)
    }

    public static func fromRawNTHandle(_ handle: UnsafeMutableRawPointer?, width: UInt32,
                                       height: UInt32, format: SurfacePixelFormat) throws -> Self {
        try rawHandle(handle, take: true, size: (width, height), format: format)
    }

    private static func rawHandle(_ raw: UnsafeMutableRawPointer?, take: Bool, size: (UInt32, UInt32),
                                  format: SurfacePixelFormat) throws -> Self {
        let kind = try WindowsTextureFormat(format)
        try kind.validateDimensions(size)
        let handle = try WindowsSharedHandle(raw, takingOwnership: take)
        return fromHandle(handle, size: size, format: kind, slice: 0).withFormat(format)
    }

    /// Borrow a live ID3D11Texture2D created with D3D11_RESOURCE_MISC_SHARED_NTHANDLE.
    public static func fromD3D11Texture(_ texture: UnsafeMutableRawPointer?, arraySlice: UInt32 = 0) throws -> Self {
        try resource(texture, d3d12: false, slice: arraySlice)
    }

    /// Borrow a live ID3D12Resource allocated on a shareable heap.
    public static func fromD3D12Resource(_ resource: UnsafeMutableRawPointer?, arraySlice: UInt32 = 0) throws -> Self {
        try Self.resource(resource, d3d12: true, slice: arraySlice)
    }

    private static func resource(_ pointer: UnsafeMutableRawPointer?, d3d12: Bool,
                                 slice: UInt32) throws -> Self {
        let desc = try WindowsShare.descriptor(pointer, d3d12: d3d12)
        try desc.validate(slice: slice)
        let shared = try WindowsShare.pointer { rune_win_share_texture(pointer, d3d12 ? 1 : 0, $0, $1) }
        return fromHandle(WindowsSharedHandle(shared), size: (desc.width, desc.height), format: desc.format, slice: slice)
    }

    public func withFormat(_ format: SurfacePixelFormat) -> Self {
        var copy = self
        copy.format = format
        return copy
    }

    public func withFullRange(_ fullRange: Bool) -> Self {
        guard let kind = try? WindowsTextureFormat(format) else { return self }
        return withFormat(kind.format(fullRange: fullRange))
    }

    public func arraySlice(_ index: UInt32) -> Self {
        var copy = self
        copy.arraySliceIndex = index
        return copy
    }

    public func acquireFence(_ name: String, value: UInt64) -> Self {
        withProducerFence(.windows(.init(name: name, handle: nil, value: value)))
    }

    public func withColor(_ value: SurfaceColorInfo) -> Self {
        var copy = self
        copy.color = value
        return copy
    }

    public func withHDRPeakNits(_ value: Float) -> Self {
        var copy = self
        copy.hdrPeakNits = SurfaceHDR.sanitizePeakNits(value)
        return copy
    }

    public func withProducerFence(_ fence: ProducerFence) -> Self {
        var copy = self
        copy.producerFence = fence
        return copy
    }

    public consuming func onRelease(_ action: @escaping @Sendable () throws -> Void) -> Self {
        attachRelease(FrameRelease { try? action() })
        return self
    }

    internal mutating func attachRelease(_ release: FrameRelease) {
        if isKnownUniquelyReferenced(&recycle) {
            var previous = recycle?.take()
            FrameRelease.disarmIfUnique(&previous)
        }
        let slot = FrameReleaseSlot()
        slot.attach(release)
        recycle = slot
    }

    fileprivate func takeRelease() -> FrameRelease? { recycle?.take() }

    internal func validate() throws {
        try WindowsTextureFormat(format).validateDimensions(size)
        if handle == nil { try WindowsShare.validateName(name) }
        if let name = producerFence?.d3d12?.name { try WindowsShare.validateName(name) }
        if let release { try WindowsShare.validateName(release.name) }
    }

    /// Rune signals this named D3D11/D3D12 fence after it copies the publication.
    /// Values must increase. A publication superseded before its first draw signals nothing.
    public func releaseFence(_ name: String, value: UInt64) -> Self {
        var copy = self
        copy.release = (name, value)
        return copy
    }

    /// The Direct3D adapter selected for the most recently created Rune window.
    public static var adapterLUID: (high: Int32, low: UInt32)? {
        var high: Int32 = 0
        var low: UInt32 = 0
        return rune_win_shared_adapter(&high, &low) != 0 ? (high, low) : nil
    }
}

extension NativeSurface {
    /// Publish a new picture, including when a producer recycles its resource name or frame ID.
    /// Without a release fence the producer must arrange its own synchronization before reusing the texture.
    public func pushShared(_ texture: SharedTexture, frameId: UInt64) throws {
        try pushSharedOriented(texture, orient: .up, frameId: frameId)
    }

    public func pushSharedOriented(_ texture: SharedTexture, orient: Orient, frameId: UInt64) throws {
        guard orient.isValid else { throw FrameError.invalidOrient }
        try texture.validate()
        replaceFrame(NativeSurfaceVideoFrame(id: frameId, size: (texture.width, texture.height), format: texture.format,
                                             color: texture.color, orient: orient, source: .shared(WindowsSharedFrame(texture, sources: windowsSources)),
                                             hdrPeakNits: texture.color.transfer.isHDR ? texture.hdrPeakNits : nil))
    }
}

/// Per-source cache for a producer rotating through named shared buffers.
/// NT handles already own their opened COM wrappers and retain native identity.
/// Each wrapper reopens itself on a newly selected or recovered device.
internal final class WindowsSurfaceSources: @unchecked Sendable {
    private struct Opened {
        let name: [UInt16]
        let handle: WindowsSharedHandle
        let lastImport: UInt64
    }
    private let lock = NSLock()
    private var entries: [Opened] = []
    private var imports: UInt64 = 0
    private static let capacity = 6

    var owner: UInt64 { UInt64(UInt(bitPattern: ObjectIdentifier(self))) }
    var count: Int { lock.withLock { entries.count } }

    func resolve(_ texture: SharedTexture) -> WindowsSharedHandle? {
        lock.withLock {
            imports &+= 1
            let now = imports
            entries.removeAll { now &- $0.lastImport > UInt64(Self.capacity) }
            guard !texture.name.isEmpty, let source = texture.handle else { return texture.handle }
            let name = Array(texture.name.utf16)
            let cached = entries.firstIndex { $0.name == name }.map { entries.remove(at: $0).handle }
            if entries.count >= Self.capacity { entries.removeFirst() }
            let handle = cached ?? source
            entries.append(Opened(name: name, handle: handle, lastImport: now))
            return handle
        }
    }

    func trimIdle() { rune_win_shared_trim_owner(owner, 1) }
    func clear() {
        lock.withLock { entries.removeAll() }
        rune_win_shared_trim_owner(owner, 0)
    }
    deinit { rune_win_shared_trim_owner(owner, 0) }
}

/// One publication, shared by every placement, renderer, and headless reader.
/// After the producer's fence has been signaled only the owned snapshot may be sampled.
public final class WindowsSharedFrame: @unchecked Sendable {
    public let texture: SharedTexture
    private let lock = NSLock()
    private var captured: Result<OpaquePointer, NativeSurfaceError>?
    private var pixels: [Data]?

    internal let sources: WindowsSurfaceSources
    internal init(_ texture: SharedTexture, sources: WindowsSurfaceSources) {
        self.texture = texture
        self.sources = sources
    }

    deinit {
        if case .success(let snapshot) = captured { rune_win_shared_destroy(snapshot) }
    }

    // Kept separately from the snapshot. Source slots and user callbacks
    // may retire as soon as the owned GPU copy has completed.
    private final class ProducerRead: Sendable {
        let handle: WindowsSharedHandle?
        let fence: ProducerFence?
        let recycle: FrameRelease?

        init(_ texture: SharedTexture) {
            handle = texture.handle
            fence = texture.producerFence
            recycle = texture.takeRelease()
        }
    }

    private func snapshot(gpuCopy: Bool) throws -> OpaquePointer {
        lock.lock()
        var owner: ProducerRead?
        var copied: OpaquePointer?
        defer {
            lock.unlock()
            if let owner, let copied {
                rune_win_shared_when_ready(copied, Unmanaged.passRetained(owner).toOpaque()) { raw in
                    if let raw { Unmanaged<ProducerRead>.fromOpaque(raw).release() }
                }
            }
        }
        if let captured { return try captured.get() }
        if !gpuCopy { try texture.producerFence?.requireReadyForCPU() }
        let format = try WindowsTextureFormat(texture.format)
        let opened = sources.resolve(texture)
        defer { withExtendedLifetime(opened) {} }
        let name = opened == nil ? Array(texture.name.utf16) + [0] : []
        let acquire = texture.producerFence?.d3d12
        let wait = acquire?.handle == nil ? (acquire?.name.map { Array($0.utf16) + [0] } ?? []) : []
        let release = texture.release.map { Array($0.name.utf16) + [0] } ?? []
        owner = ProducerRead(texture)
        // Cache failures too. An attempted submission can signal the
        // producer's release fence even if descriptor validation fails.
        do {
            let result = try name.withUnsafeBufferPointer { name in
                try wait.withUnsafeBufferPointer { wait in
                    try release.withUnsafeBufferPointer { release in
                        var request = RuneWinTextureRequest()
                        request.name = name.isEmpty ? nil : name.baseAddress
                        request.handle = opened?.pointer
                        request.width = texture.width
                        request.height = texture.height
                        request.array_slice = texture.arraySliceIndex
                        request.dxgi_format = format.rawValue
                        request.acquire_name = wait.isEmpty ? nil : wait.baseAddress
                        request.acquire_handle = acquire?.handle?.pointer
                        request.acquire_value = acquire?.value ?? 0
                        request.release_name = release.isEmpty ? nil : release.baseAddress
                        request.release_value = texture.release?.value ?? 0
                        return try WindowsShare.pointer {
                            rune_win_shared_capture_owned(&request, sources.owner, gpuCopy ? 1 : 0, $0, $1)
                        }
                    }
                }
            }
            captured = .success(result)
            copied = result
            return result
        } catch {
            let failure = error as? NativeSurfaceError ?? .importFailed(String(describing: error))
            captured = .failure(failure)
            throw failure
        }
    }

    internal func withSnapshot<T>(gpuCopy: Bool, _ body: (OpaquePointer) throws -> T) throws -> T {
        let pointer = try snapshot(gpuCopy: gpuCopy)
        return try withExtendedLifetime(self) { try body(pointer) }
    }

    internal func bytePlanes() throws -> [Data] {
        let source = try snapshot(gpuCopy: false)
        return try lock.withLock {
            if let pixels { return pixels }
            let sizes = try texture.format.planeByteSizes(width: texture.width, height: texture.height)
            var first = Data(count: sizes[0])
            var second = Data(count: sizes.count == 2 ? sizes[1] : 0)
            var message = [CChar](repeating: 0, count: 512)
            let ok = first.withUnsafeMutableBytes { (a: UnsafeMutableRawBufferPointer) in
                second.withUnsafeMutableBytes { (b: UnsafeMutableRawBufferPointer) in
                    message.withUnsafeMutableBufferPointer {
                        rune_win_shared_read_planes(source, a.bindMemory(to: UInt8.self).baseAddress, a.count,
                                                    b.bindMemory(to: UInt8.self).baseAddress, b.count,
                                                    $0.baseAddress, $0.count)
                    }
                }
            }
            guard ok != 0 else { throw WindowsShare.failure(message) }
            let result = sizes.count == 2 ? [first, second] : [first]
            pixels = result
            return result
        }
    }

    #if canImport(CRuneGL)
    /// D3D11 presentation copies the owned texture through WGL_NV_DX_interop2.
    /// NV12 and P010 are split on the GPU. If native WGL sharing fails the
    /// caller can still upload the same captured revision from staging.
    internal func copyOnGPU(renderer: OpaquePointer, key: UInt64, token: UInt64, standalone: Bool,
                            uploader: WindowsDecodedUploader?) throws -> Bool {
        let format: SurfacePixelFormat = texture.format == .bgra ? .rgba : texture.format
        let width = Int32(texture.width), height = Int32(texture.height)
        func copy(_ packed: RuneGLSurfaceCopy?, _ pair: RuneGLPlaneCopy?, _ source: UnsafeMutableRawPointer) -> Bool {
            if standalone {
                return rune_gl_planes_copy(renderer, key, width, height, Int32(format.rawValue),
                                           packed, pair, source, nil, 0) != 0
            }
            return rune_gl_surface_copy_planes(renderer, key, token, width, height, Int32(format.rawValue),
                                               packed, pair, source, nil, 0) != 0
        }
        return try withSnapshot(gpuCopy: true) { frame in
            if format.isBiplanar {
                guard let uploader, let image = rune_win_shared_texture(frame) else { return false }
                var planes = RuneWinPlaneCopy(uploader: uploader.handle, texture: image, width: texture.width,
                                              height: texture.height, interop: 1, transferred_on_gpu: 0)
                return copy(nil, rune_win_plane_copy_gl, &planes)
            }
            return copy(rune_win_shared_copy_gl, nil, UnsafeMutableRawPointer(frame))
        }
    }
    #endif

    internal func bytes() throws -> Data {
        guard !texture.format.isBiplanar else {
            throw NativeSurfaceError.importFailed("a bi-planar view requires both texture planes")
        }
        return try bytePlanes()[0]
    }
}
#endif
