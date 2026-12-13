#if canImport(CRuneGL) && (os(Linux) || os(Android) || os(Windows))
import Foundation
import CRuneGL
import RuneRef
#if os(Android)
import Android
import CRuneAndroid
#elseif os(Windows)
import ucrt
#else
import Glibc
#endif

/// The loader runs on whichever thread owns the current GL context. It
/// never retains borrowed shader strings or moves driver calls to a worker.
final class GLProgramCache: @unchecked Sendable {
    static let shared = GLProgramCache()
    @TaskLocal static var requested: GLDeviceProgramCache?

    private struct Device: Hashable {
        let vendor: String
        let renderer: String
        let version: String
        let es: Bool
        #if os(Android)
        // An explicit host override selects a distinct cache even for the same adapter.
        let cacheRoot = AndroidApp.cacheDir?.appendingPathComponent(PipelineCache.androidDirectory, isDirectory: true)
        #endif

        var vendorID: UInt32 {
            vendor.lowercased().contains("nvidia") ? 0x10de : 0
        }

        func key(appID: String?) -> [UInt8] {
            PipelineCache.computeKey(.init(
                vendor: vendorID, device: 0,
                name: renderer, driver: vendor, driverInfo: version,
                apiVersion: es ? 300 : 410, driverVersion: 0,
                pipelineCacheUUID: SIMD16(repeating: 0),
                shaderFingerprint: (es ? "Rune-GLES-RUNEGLP1:" : "Rune-GL-RUNEGLP1:") + RenderShaderIDs.gl,
                appID: appID))
        }
    }

    private final class Borrow {
        let cache: GLDeviceProgramCache
        let key: [UInt8]
        init(_ cache: GLDeviceProgramCache, _ key: [UInt8]) {
            self.cache = cache
            self.key = key
        }
    }

    private let lock = NSLock()
    private var devices: [Device: GLDeviceProgramCache] = [:]
    private var installed = false
    #if os(Android)
    private var directory: URL? { AndroidApp.cacheDir }
    #else
    private var directory: URL?
    #endif
    private let appID: String?
    private let policy: PipelineCache.PrunePolicy
    private let override: String?
    private let nvidiaCache: String?
    private let linuxDesktop: Bool

    private init() {
        let env = ProcessInfo.processInfo.environment
        override = env["RUNE_PIPELINE_CACHE"]
        nvidiaCache = env["__GL_SHADER_DISK_CACHE"]
        #if os(Android)
        appID = nil
        policy = .private
        linuxDesktop = false
        #elseif os(Windows)
        appID = Bundle.main.executablePath.flatMap { PipelineCache.appIdentity(executable: $0) }
        if let root = PipelineCache.windowsCacheRoot(env["LOCALAPPDATA"]) {
            directory = URL(fileURLWithPath: root, isDirectory: true)
                .appendingPathComponent("Rune", isDirectory: true)
                .appendingPathComponent("pipeline-cache", isDirectory: true)
        }
        policy = .shared(maxBins: 8)
        linuxDesktop = false
        #else
        if let path = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe") {
            appID = PipelineCache.appIdentity(executable: path)
        } else {
            appID = nil
        }
        directory = PipelineCache.linuxCacheDirectory(
            xdgCacheHome: env["XDG_CACHE_HOME"], home: env["HOME"])
        policy = .shared(maxBins: PipelineCache.linuxMaxFiles)
        linuxDesktop = true
        #endif
    }

    func install(_ resolve: RuneGLResolve) {
        lock.withLock {
            guard !installed, directory != nil, GpuStartupPolicy.cacheOverride(override) != false else { return }
            installed = rune_gl_install_program_cache(resolve, glCacheBegin, glCacheFinish) != 0
        }
    }

    private func acquire(_ device: Device) -> GLDeviceProgramCache? {
        guard PipelineCache.shouldOpen(
            override: override, apiEnabled: pipelineCacheEnabled(), linuxDesktop: linuxDesktop,
            vendor: device.vendorID, driver: device.vendor, info: device.version, nvidiaGLCache: nvidiaCache
        ) else { return nil }
        if let requested = Self.requested, requested.matchesDevice(device.key(appID: appID)) {
            return requested
        }
        #if os(Android)
        let (existing, root) = (lock.withLock { devices[device] }, device.cacheRoot)
        #else
        let (existing, root) = lock.withLock { (devices[device], directory) }
        #endif
        if let existing { return existing }
        // Keep GL archive pruning independent of Vulkan files in a shared
        // cache directory. They can be built by different app processes.
        guard let directory = root?.appendingPathComponent("gl", isDirectory: true) else { return nil }
        let cache = GLDeviceProgramCache(directory: directory, key: device.key(appID: appID), policy: policy)
        return lock.withLock {
            if let existing = devices[device] { return existing }
            devices[device] = cache
            return cache
        }
    }

    func compositorCache(for adapter: DisplayGpuAdapter) -> CompositorPipelineCache? {
        guard lock.withLock({ installed }), let vendor = adapter.vendor, let version = adapter.version,
              adapter.backend == .openGL || adapter.backend == .openGLES else { return nil }
        let device = Device(vendor: vendor, renderer: adapter.device, version: version, es: adapter.backend == .openGLES)
        return acquire(device).map(CompositorPipelineCache.init)
    }

    static func programKey(_ source: RuneGLProgramKey) -> [UInt8]? {
        var fields: [UInt8] = []
        PipelineCache.append(source.es, to: &fields)
        PipelineCache.append(source.variant, to: &fields)
        for field in [source.vertex_prefix, source.vertex_defines, source.vertex,
                      source.fragment_prefix, source.fragment] {
            guard let field else { return nil }
            let count = strlen(field)
            PipelineCache.append(UInt64(count), to: &fields)
            fields.append(contentsOf: UnsafeRawBufferPointer(start: field, count: count))
        }
        return Blake3.hash(fields)
    }

    fileprivate func begin(
        _ source: RuneGLProgramKey, to output: UnsafeMutablePointer<RuneGLProgramBinary>
    ) -> UnsafeMutableRawPointer? {
        guard let vendor = source.vendor, let renderer = source.renderer, let version = source.version else { return nil }
        let device = Device(vendor: String(cString: vendor), renderer: String(cString: renderer),
                            version: String(cString: version), es: source.es != 0)
        guard let cache = acquire(device), let key = Self.programKey(source) else { return nil }
        if let binary = cache.begin(key), let buffer = malloc(binary.bytes.count) {
            let pointer = buffer.assumingMemoryBound(to: UInt8.self)
            _ = binary.bytes.withUnsafeBytes { raw in
                memcpy(buffer, raw.baseAddress!, raw.count)
            }
            output.pointee = RuneGLProgramBinary(
                format: binary.format, length: Int32(binary.bytes.count), bytes: pointer)
        }
        return Unmanaged.passRetained(Borrow(cache, key)).toOpaque()
    }

    fileprivate static func finish(_ token: UnsafeMutableRawPointer, binary: RuneGLProgramBinary?, invalid: Bool) {
        let borrow = Unmanaged<Borrow>.fromOpaque(token).takeRetainedValue()
        var replacement: GLProgramArchive.Binary?
        if let binary, let bytes = binary.bytes, binary.length > 0, binary.length <= PipelineCache.maxBytes {
            replacement = GLProgramArchive.Binary(
                format: binary.format, bytes: Array(UnsafeBufferPointer(start: bytes, count: Int(binary.length))))
        }
        borrow.cache.finish(borrow.key, binary: replacement, invalid: invalid)
    }

    func releaseIdle() {
        let caches = lock.withLock { Array(devices.values) }
        for cache in caches { cache.requestRelease() }
    }

    func drain(until deadline: Date) -> Bool {
        remainingDrains(until: deadline) == 0
    }

    func remainingDrains(until deadline: Date) -> Int {
        let caches = lock.withLock { Array(devices.values) }
        for cache in caches { cache.requestRelease() }
        return caches.reduce(into: 0) { remaining, cache in
            if !cache.coordinator.waitForDrain(until: deadline) { remaining += 1 }
        }
    }
}

private func glCacheBegin(
    _ source: UnsafePointer<RuneGLProgramKey>?, _ output: UnsafeMutablePointer<RuneGLProgramBinary>?
) -> UnsafeMutableRawPointer? {
    guard let source, let output else { return nil }
    return GLProgramCache.shared.begin(source.pointee, to: output)
}

private func glCacheFinish(
    _ token: UnsafeMutableRawPointer?, _ binary: UnsafePointer<RuneGLProgramBinary>?, _ invalid: Int32
) {
    guard let token else { return }
    GLProgramCache.finish(token, binary: binary?.pointee, invalid: invalid != 0)
}
#endif
