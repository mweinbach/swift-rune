#if os(Windows)
import CRuneWin32
import Foundation

internal enum WindowsShare {
    static func validateName(_ name: String) throws {
        guard !name.isEmpty, !name.utf16.contains(0) else {
            throw NativeSurfaceError.importFailed("shared resource names must be nonempty and contain no NUL")
        }
    }

    static func failure(_ message: [CChar]) -> NativeSurfaceError {
        .importFailed(String(decoding: message.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    static func pointer(_ body: (UnsafeMutablePointer<CChar>, Int) -> OpaquePointer?) throws -> OpaquePointer {
        var error = [CChar](repeating: 0, count: 512)
        let pointer = error.withUnsafeMutableBufferPointer { body($0.baseAddress!, $0.count) }
        guard let pointer else { throw failure(error) }
        return pointer
    }

    static func descriptor(_ texture: UnsafeMutableRawPointer?, d3d12: Bool) throws -> WindowsTextureDescriptor {
        var raw = RuneWinTextureDesc()
        var error = [CChar](repeating: 0, count: 512)
        let ok = error.withUnsafeMutableBufferPointer {
            rune_win_describe_texture(texture, d3d12 ? 1 : 0, &raw, $0.baseAddress, $0.count)
        }
        guard ok != 0 else { throw failure(error) }
        return WindowsTextureDescriptor(width: raw.width, height: raw.height,
                                        arraySize: raw.array_size, mipLevels: raw.mip_levels,
                                        sampleCount: raw.sample_count, format: try WindowsTextureFormat(dxgi: raw.dxgi_format))
    }
}

/// The native owner closes the NT handle only after all producer,
/// presentation and in-flight copy references have been dropped.
internal final class WindowsSharedHandle: @unchecked Sendable {
    let pointer: OpaquePointer

    init(_ pointer: OpaquePointer) { self.pointer = pointer }

    convenience init(_ raw: UnsafeMutableRawPointer?, takingOwnership: Bool) throws {
        guard WindowsTextureFormat.validHandle(raw) else {
            throw NativeSurfaceError.importFailed("invalid D3D12 shared handle")
        }
        let pointer = try WindowsShare.pointer { rune_win_handle_open(raw, takingOwnership ? 1 : 0, $0, $1) }
        self.init(pointer)
    }

    static func named(_ name: String) -> WindowsSharedHandle? {
        guard !name.isEmpty, !name.utf16.contains(0) else { return nil }
        let units = Array(name.utf16) + [0]
        return rune_win_handle_named(units).map(WindowsSharedHandle.init)
    }

    deinit { rune_win_handle_drop(pointer) }
}

internal struct WindowsAcquireFence: Sendable {
    let name: String?
    let handle: WindowsSharedHandle?
    let value: UInt64

    init(name: String?, handle: WindowsSharedHandle?, value: UInt64) {
        self.name = name
        self.handle = handle ?? name.flatMap(WindowsSharedHandle.named)
        self.value = value
    }

    func poll() throws -> Bool {
        if let name { try WindowsShare.validateName(name) }
        var error = [CChar](repeating: 0, count: 512)
        let words = handle == nil ? (name.map { Array($0.utf16) + [0] } ?? []) : []
        let status = words.withUnsafeBufferPointer { raw in
            error.withUnsafeMutableBufferPointer { message in
                rune_win_handle_poll_fence(raw.isEmpty ? nil : raw.baseAddress, handle?.pointer, value,
                                            message.baseAddress, message.count)
            }
        }
        guard status >= 0 else { throw WindowsShare.failure(error) }
        return status != 0
    }
}

public extension ProducerFence {
    internal static func windows(_ source: WindowsAcquireFence) -> Self {
        var fence = Self(value: source.value) { try source.poll() }
        fence.d3d12 = source
        return fence
    }

    static func fromD3D12NamedFence(_ name: String, value: UInt64) throws -> Self {
        try WindowsShare.validateName(name)
        return windows(.init(name: name, handle: nil, value: value))
    }

    /// Make a private duplicate of a borrowed NT fence handle.
    static func fromD3D12Handle(borrowing handle: UnsafeMutableRawPointer?, value: UInt64) throws -> Self {
        let owned = try WindowsSharedHandle(handle, takingOwnership: false)
        return windows(.init(name: nil, handle: owned, value: value))
    }

    /// A successful call transfers ownership of the supplied NT handle.
    static func fromD3D12Handle(_ handle: UnsafeMutableRawPointer?, value: UInt64) throws -> Self {
        try fromD3D12RawHandle(handle, value: value)
    }

    static func fromD3D12RawHandle(_ handle: UnsafeMutableRawPointer?, value: UInt64) throws -> Self {
        let owned = try WindowsSharedHandle(handle, takingOwnership: true)
        return windows(.init(name: nil, handle: owned, value: value))
    }
}

/// Copies unshared D3D11 decoder texture-array slices on the producer's
/// immediate context. Four reusable NT-shared slots are protected by leases.
/// When all are in use the next frame gets its own temporary allocation.
public final class D3D11FrameBridge {
    private let bridge: OpaquePointer

    /// The borrowed pointer must reference a live ID3D11Device.
    public init(device: UnsafeMutableRawPointer?) throws {
        bridge = try WindowsShare.pointer { rune_win_bridge_create(device, $0, $1) }
    }

    public var slotCount: Int { Int(rune_win_bridge_count(bridge)) }
    public func clear() { rune_win_bridge_clear(bridge) }
    deinit { rune_win_bridge_destroy(bridge) }

    /// The context and source are borrowed ID3D11DeviceContext and ID3D11Texture2D pointers.
    public func importSlice(context: UnsafeMutableRawPointer?, source: UnsafeMutableRawPointer?,
                            arraySlice: UInt32 = 0) throws -> SharedTexture {
        try copy(context: context, source: source, arraySlice: arraySlice, crop: nil)
    }

    public func importSliceRect(context: UnsafeMutableRawPointer?, source: UnsafeMutableRawPointer?,
                                arraySlice: UInt32 = 0, crop: CropRect) throws -> SharedTexture {
        try copy(context: context, source: source, arraySlice: arraySlice, crop: crop)
    }

    private func copy(context: UnsafeMutableRawPointer?, source: UnsafeMutableRawPointer?,
                      arraySlice: UInt32, crop: CropRect?) throws -> SharedTexture {
        let desc = try WindowsShare.descriptor(source, d3d12: false)
        try desc.validate(slice: arraySlice, singleMip: false)
        let region = crop ?? .full((desc.width, desc.height))
        try desc.format.validateCrop(region, size: (desc.width, desc.height))
        var signal: OpaquePointer?, value: UInt64 = 0
        let texture = try WindowsShare.pointer {
            rune_win_bridge_import(bridge, context, source, arraySlice, region.x, region.y, region.width,
                                   region.height, &signal, &value, $0, $1)
        }
        let handle = WindowsSharedHandle(texture)
        guard let signal else { throw NativeSurfaceError.importFailed("missing D3D11 bridge fence") }
        let acquire = WindowsAcquireFence(name: nil, handle: WindowsSharedHandle(signal), value: value)
        return SharedTexture.fromHandle(handle, size: region.size, format: desc.format, slice: 0)
            .withProducerFence(.windows(acquire))
    }
}

internal final class WindowsDecodedUploader {
    let handle: OpaquePointer

    init() throws {
        guard let handle = rune_win_plane_uploader_create() else {
            throw NativeSurfaceError.importFailed("unable to allocate a Windows video plane uploader")
        }
        self.handle = handle
    }

    deinit { rune_win_plane_uploader_destroy(handle) }
}

public typealias D3d11FrameBridge = D3D11FrameBridge
#endif
