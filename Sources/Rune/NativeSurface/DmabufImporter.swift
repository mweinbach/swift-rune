#if os(Linux) && canImport(CRuneGL)
import CRuneGL
import Foundation

/// Linux render node selected by the most recent surface renderer.
public struct DmabufImportTarget: Sendable, Equatable {
    public let renderNode: String?
}

public struct DmabufImportFormat: Sendable, Hashable {
    public let fourcc: UInt32
    public let modifier: UInt64
}

private struct DmabufDevice: Sendable {
    let target: DmabufImportTarget?
    let formats: [DmabufImportFormat]

    static let lock = NSLock()
    nonisolated(unsafe) static var last = DmabufDevice(target: nil, formats: [])

    static func current() -> Self {
        var path = [CChar](repeating: 0, count: 4096)
        let capacity = path.count
        guard rune_gl_dmabuf_render_node(&path, capacity) != 0 else { return Self(target: nil, formats: []) }
        let name = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let target = DmabufImportTarget(renderNode: name.isEmpty ? nil : name)
        func query(_ code: UInt32) -> [UInt64] {
            var modifiers = [UInt64](repeating: 0, count: 4096)
            let count = rune_gl_dmabuf_modifiers(code, &modifiers, 4096)
            return Array(modifiers.prefix(Int(count)))
        }
        // The native sampler addresses NV12 and P010 as two independent
        // byte images, so a modifier must work for both underlying planes.
        let gr88 = Set(query(0x3838_5247))
        let nv12 = gr88.intersection(query(0x2020_3852))
        let p010 = gr88.intersection(query(Dmabuf.formatABGR8888))
        var formats: [DmabufImportFormat] = []
        for layout in DmabufFormat.allCases {
            for modifier in query(layout.rawValue) {
                if layout == .nv12 && !nv12.contains(modifier) { continue }
                if layout == .p010 && !p010.contains(modifier) { continue }
                formats.append(DmabufImportFormat(fourcc: layout.rawValue, modifier: modifier))
            }
        }
        return Self(target: target, formats: formats)
    }
}

public extension Dmabuf {
    static func importTarget() -> DmabufImportTarget? {
        DmabufDevice.lock.withLock { DmabufDevice.last.target }
    }

    static func importFormats() -> [DmabufImportFormat] {
        DmabufDevice.lock.withLock { DmabufDevice.last.formats }
    }

    /// Requires a current EGL context. Call importFormats() to query the
    /// last renderer's device from a producer thread instead.
    static func importFormatsForCurrentDevice() -> [DmabufImportFormat] {
        DmabufDevice.current().formats
    }

    internal static func noteDevice() -> Bool {
        let device = DmabufDevice.current()
        DmabufDevice.lock.withLock { DmabufDevice.last = device }
        return device.target != nil
    }

    internal func importTextures(_ handle: OpaquePointer, cache: EGLImageCache, key: UInt64, token: UInt64, acquireFD: Int32) -> Bool {
        let planes = buffer.planes.map {
            RuneDmaBufPlane(fd: $0.fd, offset: $0.offset, stride: $0.stride, modifier: $0.modifier)
        }
        return importDirect {
            planes.withUnsafeBufferPointer { raw in
                var image = RuneGLExternalImage()
                image.planes = raw.baseAddress
                image.count = UInt32(raw.count)
                image.fourcc = drmFormat
                image.acquire_fd = acquireFD
                return cache.bind(handle, key: key, token: token, size: size, format: format,
                                  allocation: .init(buffer), source: image)
            }
        }
    }
}
#endif
