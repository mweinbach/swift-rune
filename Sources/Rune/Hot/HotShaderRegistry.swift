import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Thread-safe live override registry for shader sources (`*.metal`, `*.glsl`, `*.wgsl`).
///
/// `ShaderLibraryCache.load` consults `ShaderSourceRegistry.shared` ahead of precompiled
/// `.metallib` bundles so disk-edited shaders compile and hot-swap live without disabling
/// precompiled startup in normal runs.
public final class ShaderSourceRegistry: @unchecked Sendable {
    public static let shared = ShaderSourceRegistry()

    private let lock = NSLock()
    private var overrides: [String: String] = [:]
    private var revisionCounter: UInt64 = 0

    public init() {}

    public var revision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return revisionCounter
    }

    /// Registers a live shader source override for `name` (e.g. `"shader"`, `"fx_glow"`, `"light_composite"`).
    public func setOverride(named name: String, source: String) {
        lock.lock()
        overrides[name] = source
        revisionCounter &+= 1
        lock.unlock()
    }

    /// Removes a live override so loading falls back to the built-in/precompiled shader.
    public func clearOverride(named name: String) {
        lock.lock()
        overrides.removeValue(forKey: name)
        revisionCounter &+= 1
        lock.unlock()
    }

    /// Clears all shader overrides.
    public func clearAll() {
        lock.lock()
        overrides.removeAll()
        revisionCounter &+= 1
        lock.unlock()
    }

    /// Returns the active override source for `name`, if any.
    public func override(named name: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return overrides[name]
    }

    /// Watches `directory` for `.metal`, `.glsl`, `.vert`, `.frag`, and `.wgsl` edits, updating
    /// overrides by filename stem (for `.metal`) or filename (for GL/WGSL) and invoking `onReload`.
    public func watchDirectory(
        _ directory: URL,
        debounceMs: Int = 40,
        waker: Waker? = nil,
        onReload: @escaping @Sendable (String, String, URL) -> Void,
        onError: (@Sendable (HotBuildError) -> Void)? = nil
    ) throws -> HotFileWatcher {
        let watcher = try HotFileWatcher(
            roots: [directory],
            extensions: ["metal", "glsl", "vert", "frag", "wgsl"],
            debounceMs: debounceMs,
            waker: waker
        ) { [weak self] events in
            guard let self else { return }
            for ev in events where ev.kind != .removed {
                let ext = ev.url.pathExtension.lowercased()
                let key = (ext == "metal")
                    ? ev.url.deletingPathExtension().lastPathComponent
                    : ev.url.lastPathComponent
                do {
                    let src = try String(contentsOf: ev.url, encoding: .utf8)
                    self.setOverride(named: key, source: src)
                    onReload(key, src, ev.url)
                } catch {
                    onError?(HotBuildError(
                        source: ext,
                        file: ev.url.path,
                        message: "Failed to read shader file: \(error.localizedDescription)"
                    ))
                }
            }
        }
        watcher.start()
        return watcher
    }
}

#if canImport(Metal)
/// Compile-before-swap Metal pipeline holder for custom `Compositor` and `EffectHook` shaders.
///
/// Keeps the last working render or compute pipeline active if a live shader edit fails to compile,
/// exposing structured `HotBuildError` diagnostics for the error overlay.
public final class HotPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var renderPSO: MTLRenderPipelineState?
    private var computePSO: MTLComputePipelineState?
    private var compiledDeviceKey: DeviceKey?
    private var currentError: HotBuildError?
    private var generationValue: UInt64 = 0
    public let label: String

    public init(label: String) {
        self.label = label
    }

    public var renderPipeline: MTLRenderPipelineState? {
        lock.lock()
        defer { lock.unlock() }
        return renderPSO
    }

    public var computePipeline: MTLComputePipelineState? {
        lock.lock()
        defer { lock.unlock() }
        return computePSO
    }

    public var lastError: HotBuildError? {
        lock.lock()
        defer { lock.unlock() }
        return currentError
    }

    public var generation: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }

    public var deviceKey: DeviceKey? {
        lock.lock()
        defer { lock.unlock() }
        return compiledDeviceKey
    }

    /// Compiles a Metal render pipeline from `source` before swapping it in.
    /// On error, retains any existing working pipeline and returns `.failure(HotBuildError)`.
    @discardableResult
    public func reloadRender(
        source: String,
        vertexFunction: String,
        fragmentFunction: String,
        pixelFormat: MTLPixelFormat,
        blending: Bool = true,
        device: MTLDevice,
        deviceKey: DeviceKey? = nil,
        file: String? = nil,
        waker: Waker? = nil
    ) -> Result<MTLRenderPipelineState, HotBuildError> {
        do {
            let lib = try MetalShaderVersion.makeLibrary(source: source, on: device)
            guard let vs = lib.makeFunction(name: vertexFunction) else {
                throw HotBuildError(source: "metal", file: file, message: "[\(label)] Missing vertex function '\(vertexFunction)'")
            }
            guard let fs = lib.makeFunction(name: fragmentFunction) else {
                throw HotBuildError(source: "metal", file: file, message: "[\(label)] Missing fragment function '\(fragmentFunction)'")
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.label = label
            desc.vertexFunction = vs
            desc.fragmentFunction = fs
            if let att = desc.colorAttachments[0] {
                att.pixelFormat = pixelFormat
                att.isBlendingEnabled = blending
                if blending {
                    att.rgbBlendOperation = .add
                    att.alphaBlendOperation = .add
                    att.sourceRGBBlendFactor = .one
                    att.sourceAlphaBlendFactor = .one
                    att.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
            }
            let pso = try device.makeRenderPipelineState(descriptor: desc)
            lock.lock()
            renderPSO = pso
            compiledDeviceKey = deviceKey
            currentError = nil
            generationValue &+= 1
            lock.unlock()
            waker?.wake()
            return .success(pso)
        } catch let err as HotBuildError {
            lock.lock()
            currentError = err
            lock.unlock()
            waker?.wake()
            return .failure(err)
        } catch {
            let buildErr = HotBuildError(source: "metal", file: file, message: "[\(label)] \(error.localizedDescription)")
            lock.lock()
            currentError = buildErr
            lock.unlock()
            waker?.wake()
            return .failure(buildErr)
        }
    }

    /// Compiles a Metal compute pipeline from `source` before swapping it in.
    /// On error, retains any existing working pipeline and returns `.failure(HotBuildError)`.
    @discardableResult
    public func reloadCompute(
        source: String,
        kernelFunction: String,
        device: MTLDevice,
        deviceKey: DeviceKey? = nil,
        file: String? = nil,
        waker: Waker? = nil
    ) -> Result<MTLComputePipelineState, HotBuildError> {
        do {
            let lib = try MetalShaderVersion.makeLibrary(source: source, on: device)
            guard let fn = lib.makeFunction(name: kernelFunction) else {
                throw HotBuildError(source: "metal", file: file, message: "[\(label)] Missing compute kernel '\(kernelFunction)'")
            }
            let pso = try device.makeComputePipelineState(function: fn)
            lock.lock()
            computePSO = pso
            compiledDeviceKey = deviceKey
            currentError = nil
            generationValue &+= 1
            lock.unlock()
            waker?.wake()
            return .success(pso)
        } catch let err as HotBuildError {
            lock.lock()
            currentError = err
            lock.unlock()
            waker?.wake()
            return .failure(err)
        } catch {
            let buildErr = HotBuildError(source: "metal", file: file, message: "[\(label)] \(error.localizedDescription)")
            lock.lock()
            currentError = buildErr
            lock.unlock()
            waker?.wake()
            return .failure(buildErr)
        }
    }

    /// Convenience helper borrowing a `GpuHandle` for off-frame render pipeline reload.
    @discardableResult
    public func reloadRender(
        source: String,
        vertexFunction: String,
        fragmentFunction: String,
        pixelFormat: MTLPixelFormat,
        blending: Bool = true,
        gpu: GpuHandle,
        file: String? = nil,
        waker: Waker? = nil
    ) -> Result<MTLRenderPipelineState, HotBuildError> {
        guard let result = gpu.with({ device, _ in
            reloadRender(
                source: source,
                vertexFunction: vertexFunction,
                fragmentFunction: fragmentFunction,
                pixelFormat: pixelFormat,
                blending: blending,
                device: device,
                deviceKey: gpu.key,
                file: file,
                waker: waker
            )
        }) else {
            return .failure(HotBuildError(source: "metal", file: file, message: "[\(label)] GPU handle is lost"))
        }
        return result
    }

    /// Convenience helper borrowing a `GpuHandle` for off-frame compute pipeline reload.
    @discardableResult
    public func reloadCompute(
        source: String,
        kernelFunction: String,
        gpu: GpuHandle,
        file: String? = nil,
        waker: Waker? = nil
    ) -> Result<MTLComputePipelineState, HotBuildError> {
        guard let result = gpu.with({ device, _ in
            reloadCompute(
                source: source,
                kernelFunction: kernelFunction,
                device: device,
                deviceKey: gpu.key,
                file: file,
                waker: waker
            )
        }) else {
            return .failure(HotBuildError(source: "metal", file: file, message: "[\(label)] GPU handle is lost"))
        }
        return result
    }
}
#endif
