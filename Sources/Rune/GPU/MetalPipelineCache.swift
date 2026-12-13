#if !os(WASI)
import Foundation
import RuneRef
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Metal archives need a file URL for both opening and serialization. Keep
/// the original file alive for the lifetime of a loaded archive. Snapshot
/// files are independent and can be removed immediately after reading.
final class MetalArchiveStore<Archive>: @unchecked Sendable {
    private static var magic: [UInt8] { Array("RUNEMPC1".utf8) }
    private let header: [UInt8]
    private let archive: Archive?
    private let loadedFile: URL?
    private let archiveLock = NSLock()
    private let stateLock = NSLock()
    private var cached: [UInt8]?
    private var epoch: UInt64 = 0
    private var misses: UInt64 = 0
    private let memory = GpuCpuMemory()
    var wgpuCpuLeasedBytes: Int { memory.bytes }

    private func syncMemory() {
        memory.sync(backing: header.capacity + (cached?.capacity ?? 0), archiveOpen: available)
    }

    var missCount: UInt64 { stateLock.withLock { misses } }
    var available: Bool { archive != nil }

    private static func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rune-pipeline-cache-\(UUID().uuidString).metalar")
    }

    init(
        name: String, os: String, data: [UInt8]?, fallback: Bool, label: String,
        scopes: GpuErrorScopeStack?, open: (URL?) throws -> Archive
    ) throws {
        header = Self.magic + Blake3.hash(Array("\(name)\n\(os)".utf8))
        if let data, data.count > header.count, data.starts(with: header) {
            let path = Self.temporaryFile()
            do {
                try Data(data.dropFirst(header.count)).write(to: path, options: .withoutOverwriting)
                archive = try open(path)
                loadedFile = path
                cached = data
                syncMemory()
                return
            } catch {
                try? FileManager.default.removeItem(at: path)
            }
        }
        if data != nil && !fallback {
            let message = "\(label): unusable pipeline cache data for this Metal device or OS"
            if scopes?.capture(.validation, message: message) != true {
                throw GpuValidationError(message)
            }
        }
        archive = try? open(nil)
        loadedFile = nil
        syncMemory()
    }

    deinit {
        if let loadedFile { try? FileManager.default.removeItem(at: loadedFile) }
    }

    /// Do not serialize the ordinary compilation path. Each pipeline has
    /// its own descriptor. Only mutation of the shared driver archive needs
    /// serialization with getData().
    func make<State>(
        attach: (Archive) -> Void, make: (_ failOnMiss: Bool) throws -> State,
        add: (Archive) throws -> Void
    ) throws -> State {
        guard let archive else { return try make(false) }
        attach(archive)
        if let state = try? make(true) { return state }
        stateLock.withLock { misses &+= 1 }
        let state = try make(false)
        archiveLock.withLock {
            do {
                try add(archive)
                stateLock.withLock {
                    epoch &+= 1
                    cached = nil
                    syncMemory()
                }
            } catch {
                // Compiling succeeded. A driver can decline to persist
                // a particular pipeline while keeping the rest usable.
            }
        }
        return state
    }

    func getData(serialize: (Archive, URL) throws -> Void) -> [UInt8]? {
        guard let archive else { return nil }
        if let bytes = stateLock.withLock({ cached }) { return bytes }
        let path = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: path) }
        let start: UInt64
        do {
            let snapshot = try archiveLock.withLock {
                let state = stateLock.withLock { (epoch, cached) }
                if state.1 == nil { try serialize(archive, path) }
                return state
            }
            if let bytes = snapshot.1 { return bytes }
            start = snapshot.0
        } catch {
            return nil
        }
        guard let payload = try? Data(contentsOf: path, options: .mappedIfSafe),
              !payload.isEmpty, payload.count <= Int.max - header.count else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(header.count + payload.count)
        bytes.append(contentsOf: header)
        bytes.append(contentsOf: payload)
        // A concurrent add after serialization must keep the cache dirty.
        stateLock.withLock {
            if epoch == start && cached == nil {
                cached = bytes
                syncMemory()
            }
        }
        return bytes
    }
}

#if canImport(Metal)
/// Device-specific binary archives for native render and compute pipelines.
/// Call getData() away from frame submission because Metal serializes to disk.
public final class MetalPipelineCache: @unchecked Sendable {
    public let device: MTLDevice
    private let store: MetalArchiveStore<MTLBinaryArchive>
    public var available: Bool { store.available }
    public var missCount: UInt64 { store.missCount }

    public init(
        device: MTLDevice, data: [UInt8]? = nil, fallback: Bool = true,
        label: String = "Rune pipeline cache", scopes: GpuErrorScopeStack? = nil
    ) throws {
        self.device = device
        store = try .init(name: device.name, os: ProcessInfo.processInfo.operatingSystemVersionString,
                          data: data, fallback: fallback, label: label, scopes: scopes) { url in
            let descriptor = MTLBinaryArchiveDescriptor()
            descriptor.url = url
            return try device.makeBinaryArchive(descriptor: descriptor)
        }
    }

    public func getData() -> [UInt8]? {
        autoreleasepool {
            store.getData { archive, file in try archive.serialize(to: file) }
        }
    }

    public func makeRenderPipelineState(descriptor: MTLRenderPipelineDescriptor) throws -> MTLRenderPipelineState {
        guard descriptor.vertexFunction?.device === device,
              descriptor.fragmentFunction.map({ $0.device === device }) ?? true else {
            throw GpuValidationError("Render pipeline shaders and binary archive belong to different devices")
        }
        let previous = descriptor.binaryArchives
        defer { descriptor.binaryArchives = previous }
        return try autoreleasepool {
            try store.make(
                attach: { descriptor.binaryArchives = [$0] },
                make: { failOnMiss in
                    try device.makeRenderPipelineState(descriptor: descriptor,
                                                       options: failOnMiss ? .failOnBinaryArchiveMiss : [],
                                                       reflection: nil)
                },
                add: { try $0.addRenderPipelineFunctions(descriptor: descriptor) }
            )
        }
    }

    public func makeComputePipelineState(descriptor: MTLComputePipelineDescriptor) throws -> MTLComputePipelineState {
        guard descriptor.computeFunction?.device === device else {
            throw GpuValidationError("Compute function and binary archive belong to different devices")
        }
        let previous = descriptor.binaryArchives
        defer { descriptor.binaryArchives = previous }
        return try autoreleasepool {
            try store.make(
                attach: { descriptor.binaryArchives = [$0] },
                make: { failOnMiss in
                    try device.makeComputePipelineState(descriptor: descriptor,
                                                        options: failOnMiss ? .failOnBinaryArchiveMiss : [],
                                                        reflection: nil)
                },
                add: { try $0.addComputePipelineFunctions(descriptor: descriptor) }
            )
        }
    }
}
#endif
#endif
