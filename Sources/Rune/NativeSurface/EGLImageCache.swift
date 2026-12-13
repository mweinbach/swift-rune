#if (os(Linux) || os(Android)) && canImport(CRuneGL)
import CRuneGL

/// EGL image siblings refer to the same allocation. Cache the imported
/// storage per renderer while establishing a fresh texture and producer
/// fence for each submitted frame.
internal final class EGLImageCache {
    struct Allocation {
        private weak var buffer: DmabufBuffer?
        private let raw: UInt
        private let descriptor: AHardwareBufferDesc?
        private let bufferID: UInt64?
        let bytes: UInt64

        init(_ buffer: DmabufBuffer) {
            self.buffer = buffer
            raw = 0
            descriptor = nil
            bufferID = nil
            bytes = buffer.estimatedBytes
        }

        #if os(Android)
        init(raw: UnsafeMutableRawPointer, desc: AHardwareBufferDesc) {
            self.raw = UInt(bitPattern: raw)
            descriptor = desc
            var id: UInt64 = 0
            bufferID = rune_gl_hardware_buffer_id(raw, &id) != 0 ? id : nil
            bytes = 0
        }
        #endif

        var alive: Bool { descriptor != nil || buffer != nil }

        func matches(_ other: Self) -> Bool {
            if let buffer { return buffer === other.buffer }
            return raw != 0 && raw == other.raw && descriptor == other.descriptor && bufferID == other.bufferID
        }
    }

    private final class Storage {
        let image: OpaquePointer
        let format: SurfacePixelFormat

        init?(_ source: RuneGLExternalImage, width: Int32, height: Int32, format: SurfacePixelFormat) {
            var source = source
            guard let image = rune_gl_external_open(width, height, Int32(format.rawValue), &source) else { return nil }
            self.image = image
            self.format = format
        }

        deinit { rune_gl_external_close(image) }
    }

    #if os(Android)
    private var ring = ExternalSlotRing<Allocation, Storage>(maxEntries: 8, maxBytes: .max)
    #else
    private var ring = ExternalSlotRing<Allocation, Storage>(maxEntries: 16, maxBytes: 512 << 20)
    #endif

    private let standalone: Bool
    private var leases: [ExternalSlotLease] = []

    init(standalone: Bool = false) {
        self.standalone = standalone
    }

    func takeLeases() -> [ExternalSlotLease] {
        defer { leases = [] }
        return leases
    }

    func begin() {
        leases.removeAll(keepingCapacity: true)
        ring.retainLive { $0.alive }
    }

    func clear() {
        leases.removeAll()
        ring.clear()
    }

    func bind(_ renderer: OpaquePointer, key: UInt64, token: UInt64, size: (UInt32, UInt32),
              format: SurfacePixelFormat, allocation: Allocation, source: RuneGLExternalImage) -> Bool {
        let width = Int32(size.0), height = Int32(size.1)
        let lookup = ring.lookup(where: { allocation.matches($0) }, fits: { $0.format == format })
        let storage: Storage
        var lease: ExternalSlotLease?
        switch lookup {
        case .hit(let entry, let reserved):
            storage = entry
            lease = reserved
        case .inUse, .miss:
            guard let imported = Storage(source, width: width, height: height, format: format) else { return false }
            storage = imported
        }
        var image = source
        image.cached = storage.image
        let ok = withExtendedLifetime(storage) {
            if standalone {
                return rune_gl_planes_external(renderer, key, width, height, Int32(format.rawValue), &image) != 0
            }
            return rune_gl_surface_import_external(renderer, key, token, width, height,
                                            Int32(format.rawValue), &image) != 0
        }
        guard ok else { return false }
        if case .miss = lookup {
            lease = ring.insert(allocation, bytes: allocation.bytes, value: storage)
        }
        if let lease { leases.append(lease) }
        return true
    }
}
#endif
