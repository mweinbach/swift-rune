import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Linux DRM fourcc codes are little endian ASCII, including on big endian hosts.
public enum DmabufFormat: UInt32, Sendable, CaseIterable {
    case argb8888 = 0x3432_5241
    case xrgb8888 = 0x3432_5258
    case abgr8888 = 0x3432_4241
    case xbgr8888 = 0x3432_4258
    case abgr2101010 = 0x3033_4241
    case xbgr2101010 = 0x3033_4258
    case argb2101010 = 0x3033_5241
    case xrgb2101010 = 0x3033_5258
    case abgr16161616F = 0x4834_4241
    case xbgr16161616F = 0x4834_4258
    case nv12 = 0x3231_564e
    case p010 = 0x3031_3050

    public var logicalPlanes: Int { self == .nv12 || self == .p010 ? 2 : 1 }

    public var defaultTransfer: SurfaceTransfer {
        switch self {
        case .abgr16161616F, .xbgr16161616F: .linear
        case .nv12, .p010: .bt709
        default: .srgb
        }
    }

    public var opaqueAlpha: Bool { rawValue & 0xff == 0x58 }

    public func surfaceFormat(fullRange: Bool = false) -> SurfacePixelFormat {
        switch self {
        case .nv12: fullRange ? .nv12Full : .nv12Video
        case .p010: fullRange ? .p010Full : .p010Video
        case .abgr16161616F, .xbgr16161616F: .rgba16Float
        default: .bgra
        }
    }

    /// The reference path consumes BGRA bytes, normalized half floats or
    /// biplanar samples. DRM AR24 stores B first and AB24 stores R first.
    internal func normalize(_ data: inout Data) {
        guard self != .argb8888 && self != .abgr16161616F && logicalPlanes == 1 else { return }
        data.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt8.self)
            switch self {
            case .xbgr16161616F:
                for offset in stride(from: 6, to: pixels.count, by: 8) {
                    pixels[offset] = 0
                    pixels[offset + 1] = 0x3c
                }
            case .argb2101010, .xrgb2101010, .abgr2101010, .xbgr2101010:
                let redFirst = self == .abgr2101010 || self == .xbgr2101010
                func byte(_ word: UInt32) -> UInt8 { UInt8(((word & 1023) * 255 + 511) / 1023) }
                for i in stride(from: 0, to: pixels.count, by: 4) {
                    let word = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self))
                    pixels[i] = byte(redFirst ? word >> 20 : word)
                    pixels[i + 1] = byte(word >> 10)
                    pixels[i + 2] = byte(redFirst ? word : word >> 20)
                    pixels[i + 3] = opaqueAlpha ? 255 : UInt8(word >> 30) * 85
                }
            default:
                let swap = self == .abgr8888 || self == .xbgr8888
                for i in stride(from: 0, to: pixels.count, by: 4) {
                    if swap { pixels.swapAt(i, i + 2) }
                    if opaqueAlpha { pixels[i + 3] = 255 }
                }
            }
        }
    }
}

public struct DmabufPlane: Sendable, Equatable {
    public var fd: Int32
    public var offset: UInt32
    public var stride: UInt32
    public var modifier: UInt64

    public init(fd: Int32, offset: UInt32 = 0, stride: UInt32, modifier: UInt64 = 0) {
        self.fd = fd
        self.offset = offset
        self.stride = stride
        self.modifier = modifier
    }

    /// Size of the descriptor range through the end of the last scanline.
    internal func span(rows: UInt32) -> UInt64 {
        UInt64(offset) + UInt64(stride) * UInt64(rows)
    }

    fileprivate struct Identity: Hashable {
        let device, inode: UInt64
    }

    fileprivate func backing() -> (length: UInt64, id: Identity)? {
        #if os(Linux) || canImport(Darwin)
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        let id = Identity(device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino))
        if info.st_size > 0 { return (UInt64(info.st_size), id) }
        // Some dma-buf exporters only implement the two size-query seeks.
        let length = lseek(fd, 0, SEEK_END)
        guard length > 0 else { return nil }
        _ = lseek(fd, 0, SEEK_SET)
        return (UInt64(length), id)
        #else
        return nil
        #endif
    }
}

/// Reusable allocation. Each producer submission gets a separate Dmabuf
/// carrying its own sync file, release callback, metadata and imported copies.
/// The designated initializer borrows file descriptors unless ownsFds is set.
public final class DmabufBuffer: Sendable {
    public let planes: [DmabufPlane]
    public let size: (UInt32, UInt32)
    public let layout: DmabufFormat
    public let sameBacking: Bool
    public let estimatedBytes: UInt64
    public var planeCount: Int { planes.count }
    public var fourcc: UInt32 { layout.rawValue }
    public var modifier: UInt64 { planes[0].modifier }
    private let ownsFds: Bool

    public convenience init(plane: DmabufPlane, size: (UInt32, UInt32), fourcc: UInt32,
                            ownsFd: Bool = false) throws {
        try self.init(planes: [plane], size: size, fourcc: fourcc, ownsFds: ownsFd)
    }

    public convenience init(planes: [DmabufPlane], size: (UInt32, UInt32), fourcc: UInt32,
                            ownsFds: Bool = false) throws {
        try self.init(planes: planes, size: size, fourcc: fourcc, ownsFds: ownsFds, inspectDescriptors: true)
    }

    internal init(planes: [DmabufPlane], size: (UInt32, UInt32), fourcc: UInt32,
                  ownsFds: Bool, inspectDescriptors: Bool) throws {
        var accepted = false
        defer { if ownsFds && !accepted { Self.closePlanes(planes) } }
        let (width, height) = size
        guard width >= 1 && height >= 1 && width <= 16_384 && height <= 16_384 else {
            throw NativeSurfaceError.dimensionsOutOfRange(width: width, height: height)
        }
        guard let layout = DmabufFormat(rawValue: fourcc) else {
            throw NativeSurfaceError.importFailed("unsupported dmabuf fourcc 0x\(String(fourcc, radix: 16))")
        }
        if layout.logicalPlanes > 1 && (width | height) & 1 != 0 {
            if layout == .p010 { throw NativeSurfaceError.oddP010Dimensions(width: width, height: height) }
            throw NativeSurfaceError.oddNv12Dimensions(width: width, height: height)
        }
        guard (1...4).contains(planes.count), let modifier = planes.first?.modifier,
              modifier != Dmabuf.modifierInvalid, planes.allSatisfy({ $0.modifier == modifier }) else {
            throw NativeSurfaceError.importFailed("dmabuf requires 1...4 planes sharing an explicit modifier")
        }
        let linear = modifier == Dmabuf.modifierLinear
        guard !linear || planes.count == layout.logicalPlanes else {
            throw NativeSurfaceError.importFailed("wrong number of planes for linear \(layout)")
        }
        let minRow = UInt32(layout.surfaceFormat().rowBytesPerPixel) * width
        var ids = Set<DmabufPlane.Identity>()
        var total: UInt64 = 0
        for (index, plane) in planes.enumerated() {
            guard plane.fd >= 0, !linear || plane.stride >= minRow else {
                throw NativeSurfaceError.importFailed("invalid dmabuf descriptor or stride on plane \(index)")
            }
            let span = plane.span(rows: linear ? height >> index : 1)
            guard span <= UInt64(Int.max) else {
                throw NativeSurfaceError.importFailed("dmabuf byte range overflows")
            }
            let length: UInt64
            if inspectDescriptors {
                guard let backing = plane.backing(),
                      (linear ? backing.length >= span : UInt64(plane.offset) < backing.length) else {
                    throw NativeSurfaceError.importFailed("dmabuf plane \(index) exceeds backing storage")
                }
                guard ids.insert(backing.id).inserted else { continue }
                length = backing.length
            } else {
                length = span
            }
            total += min(UInt64.max - total, length)
        }
        self.planes = planes
        self.size = size
        self.layout = layout
        self.ownsFds = ownsFds
        sameBacking = planes.count == 1 || ids.count == 1
        estimatedBytes = total
        accepted = true
    }

    private static func closePlanes(_ planes: [DmabufPlane]) {
        #if os(Linux) || canImport(Darwin)
        for fd in Set(planes.map(\.fd)) where fd >= 0 { _ = close(fd) }
        #endif
    }

    deinit { if ownsFds { Self.closePlanes(planes) } }
}
