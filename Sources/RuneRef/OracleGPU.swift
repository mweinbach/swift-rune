import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// GPU backend classification mirroring `wgpu::Backend` for adapter-specific reference tolerances.
public enum RefGpuBackend: String, Sendable, Equatable, Hashable, Codable {
    case metal
    case dx12
    case vulkan
    case gl
    case webgpu
    case empty
}

/// GPU device category mirroring `wgpu::DeviceType`.
public enum RefDeviceType: String, Sendable, Equatable, Hashable, Codable {
    case other
    case integratedGpu
    case discreteGpu
    case virtualGpu
    case cpu
}

/// Adapter metadata mirroring `wgpu::AdapterInfo` for `RefGpuRenderer` and tolerance selection.
public struct RefAdapterInfo: Sendable, Equatable, Hashable, Codable {
    public var name: String
    public var vendor: UInt32
    public var device: UInt32
    public var deviceType: RefDeviceType
    public var driver: String
    public var driverInfo: String
    public var backend: RefGpuBackend

    public init(
        name: String,
        vendor: UInt32 = 0,
        device: UInt32 = 0,
        deviceType: RefDeviceType = .other,
        driver: String = "",
        driverInfo: String = "",
        backend: RefGpuBackend = .empty
    ) {
        self.name = name
        self.vendor = vendor
        self.device = device
        self.deviceType = deviceType
        self.driver = driver
        self.driverInfo = driverInfo
        self.backend = backend
    }
}

/// Offscreen render target blending color space mirroring `rune::render::OFFSCREEN_FORMAT`
/// (sRGB default per #2129) and `OFFSCREEN_FORMAT_LINEAR` (linear light used by `rune-ref`).
public enum RefOffscreenFormat: String, Sendable, Equatable, Hashable {
    /// `Rgba8Unorm` / `BGRA8Unorm`: blends directly in sRGB (default offscreen format per #2129).
    case srgb
    /// `Rgba8UnormSrgb` / `BGRA8Unorm_srgb`: blends in linear light and sRGB-encodes on write
    /// (used by `rune-ref` `OracleFrame` and `RefGpuRenderer`).
    case linear

    /// Default offscreen format for `Runtime` / `Renderer` / `Offscreen` (`OFFSCREEN_FORMAT`).
    public static let offscreenDefault: RefOffscreenFormat = .srgb
    /// Linear offscreen format used by `rune-ref` differential checks (`OFFSCREEN_FORMAT_LINEAR`).
    public static let offscreenLinear: RefOffscreenFormat = .linear

    /// Matching `srgbBlend` flag for `RenderFrame` / `RefScene`.
    public var srgbBlend: Bool {
        self == .srgb
    }
}

/// Error returned by `RefGpuRenderer.tryNew()` when no GPU adapter or backend is available.
public struct RefGpuRendererError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Reference GPU tolerance, adapter probing, `RUNE_ALLOW_NO_GPU` gating, and lazy glyph-atlas
/// merging helpers mirroring `crates/rune-ref/src/gpu.rs`.
public enum OracleGPU: Sendable {
    /// Default per-channel tolerance for a single draw and for exact-blending composites (`DEFAULT_TOLERANCE`).
    public static let defaultTolerance: UInt8 = 2

    /// `(backend, pci_vendor_id, composite_tolerance)` entries measured on hardware whose
    /// fixed-function sRGB ROP pre-quantizes linear fragment output to 8 bits before blending.
    ///
    /// Direct3D 11.3 Functional Specification §17.5 permits fixed-point render target blending at
    /// output-format precision (8 bits). On NVIDIA under DX12 (`0x10DE`), four to five overlapping
    /// translucent draws into `Rgba8UnormSrgb` accumulate up to 3 LSB against the CPU oracle,
    /// whereas AMD Radeon DX12, WARP DX12, and Apple Silicon / Metal stay within 2 LSB. Single
    /// draws stay within 2 LSB on every measured adapter. NVIDIA under Vulkan is not measured and
    /// stays at 2 until measured.
    public static let measuredCompositeTolerance: [(backend: RefGpuBackend, vendor: UInt32, tolerance: UInt8)] = [
        (.dx12, 0x10DE, 3),
    ]

    /// Composite per-channel tolerance for `info`: 3 for NVIDIA under DX12 (vendor `0x10DE`), and 2
    /// everywhere else. Single-primitive checks always stay at `defaultTolerance` (2).
    public static func compositeTolerance(for info: RefAdapterInfo) -> UInt8 {
        for entry in measuredCompositeTolerance where entry.backend == info.backend && entry.vendor == info.vendor {
            return entry.tolerance
        }
        return defaultTolerance
    }

    /// Tolerance for `scene`: `defaultTolerance` (2) for a single draw, and
    /// `compositeTolerance(for:)` when several draws can blend into a pixel.
    public static func sceneTolerance(for scene: OracleScene, adapter info: RefAdapterInfo) -> UInt8 {
        scene.primitives.count > 1 ? compositeTolerance(for: info) : defaultTolerance
    }

    /// Tolerance for `RefScene`: `defaultTolerance` (2) for a single draw, and
    /// `compositeTolerance(for:)` when several draws can blend into a pixel.
    public static func sceneTolerance(for scene: RefScene, adapter info: RefAdapterInfo) -> UInt8 {
        scene.primitives.count > 1 ? compositeTolerance(for: info) : defaultTolerance
    }

    /// Whether `RUNE_ALLOW_NO_GPU` explicitly permits skipping GPU tests (`1`, `true`, `TRUE`, `yes`).
    public static func allowNoGpu(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard let value = environment["RUNE_ALLOW_NO_GPU"] else { return false }
        switch value {
        case "1", "true", "TRUE", "yes":
            return true
        default:
            return false
        }
    }

    /// Probes the host's default GPU adapter without panicking.
    /// On failure, the returned error message starts with `"no GPU adapter:"`.
    public static func probeSystemAdapter() -> Result<RefAdapterInfo, RefGpuRendererError> {
        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            let deviceType: RefDeviceType = device.hasUnifiedMemory ? .integratedGpu : .discreteGpu
            let vendor: UInt32 = device.supportsFamily(.apple1) ? 0x106B : 0
            return .success(RefAdapterInfo(
                name: device.name,
                vendor: vendor,
                device: UInt32(truncatingIfNeeded: device.registryID),
                deviceType: deviceType,
                driver: "Metal",
                driverInfo: "",
                backend: .metal
            ))
        }
        return .failure(RefGpuRendererError("no GPU adapter: MTLCreateSystemDefaultDevice returned nil"))
        #else
        return .failure(RefGpuRendererError("no GPU adapter: no native GPU backend available on this platform"))
        #endif
    }

    /// Copies up to `32×32` texels from a generated oracle `source` atlas into a lazily grown
    /// glyph atlas buffer (`atlasBytes` of width `atlasWidth`) at `(offsetX, offsetY)`, growing
    /// `atlasBytes` with zeroed rows if it is smaller than `(offsetY + copyRows) * atlasWidth`
    /// (upstream #2260: lazy 256 KiB initial glyph atlas pages).
    ///
    /// Returns the resulting atlas height in texels (`atlasBytes.count / atlasWidth`).
    @discardableResult
    public static func mergeGeneratedAtlas(
        _ source: OracleAtlas,
        into atlasBytes: inout [UInt8],
        atlasWidth: Int,
        offsetX: Int = 960,
        offsetY: Int = 960
    ) -> UInt32 {
        guard atlasWidth > 0 else { return 0 }
        let copyRows = min(Int(source.height), 32)
        let stride = Int(source.width)
        let copyCols = min(stride, 32)
        guard offsetX >= 0, offsetY >= 0, offsetY <= Int.max / atlasWidth - copyRows else {
            return UInt32(clamping: atlasBytes.count / atlasWidth)
        }
        let needBytes = (offsetY + copyRows) * atlasWidth
        if atlasBytes.count < needBytes {
            atlasBytes.append(contentsOf: repeatElement(UInt8(0), count: needBytes - atlasBytes.count))
        }
        if copyCols > 0 && offsetX <= atlasWidth - copyCols {
            for y in 0..<copyRows {
                let dstStart = (offsetY + y) * atlasWidth + offsetX
                let srcStart = y * stride
                guard srcStart + copyCols <= source.data.count,
                      dstStart + copyCols <= atlasBytes.count else { continue }
                atlasBytes[dstStart..<(dstStart + copyCols)] = source.data[srcStart..<(srcStart + copyCols)]
            }
        }
        return UInt32(atlasBytes.count / atlasWidth)
    }
}

private final class RefGpuBackendRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var factory: RefGpuRenderer.BackendFactory?

    func set(_ factory: RefGpuRenderer.BackendFactory?) {
        lock.lock()
        self.factory = factory
        lock.unlock()
    }

    func get() -> RefGpuRenderer.BackendFactory? {
        lock.lock()
        defer { lock.unlock() }
        return factory
    }
}

private let refGpuBackendRegistry = RefGpuBackendRegistry()

/// Reference GPU renderer adapter mirroring `crates/rune-ref/src/gpu.rs::GpuRenderer`.
///
/// Always configures linear-light offscreen rendering (`RefOffscreenFormat.linear`, `srgbBlend == false`)
/// to match `OracleFrame` even when `Runtime`/`Offscreen` defaults to sRGB offscreen blending (#2129).
/// Downstream modules (`Rune`, `RuneRefCLI`, `RuneRefTests`) may register a concrete GPU render
/// backend via `registerBackendFactory(_:)`, or pass a custom render closure to `init(...)`.
public final class RefGpuRenderer: @unchecked Sendable {
    public typealias RenderClosure = @Sendable (OracleScene) throws -> [UInt8]
    public typealias BackendFactory = @Sendable () -> Result<(adapter: RefAdapterInfo, render: RenderClosure), RefGpuRendererError>

    public static let defaultTolerance: UInt8 = OracleGPU.defaultTolerance

    public let adapterInfo: RefAdapterInfo
    public let offscreenFormat: RefOffscreenFormat
    private let renderHandler: RenderClosure?

    public var srgbBlend: Bool { offscreenFormat.srgbBlend }

    public init(
        adapterInfo: RefAdapterInfo,
        offscreenFormat: RefOffscreenFormat = .linear,
        render: RenderClosure? = nil
    ) {
        self.adapterInfo = adapterInfo
        self.offscreenFormat = offscreenFormat
        self.renderHandler = render
    }

    /// Registers a concrete GPU render backend factory used by `tryNew()` and `testNew()`.
    public static func registerBackendFactory(_ factory: BackendFactory?) {
        refGpuBackendRegistry.set(factory)
    }

    /// Creates a GPU reference renderer, returning an error instead of panicking when no GPU
    /// adapter or device can be initialized (matches `GpuRenderer::try_new`).
    public static func tryNew(logAdapter: Bool = true) -> Result<RefGpuRenderer, RefGpuRendererError> {
        let renderer: RefGpuRenderer
        if let factory = refGpuBackendRegistry.get() {
            switch factory() {
            case .success(let pair):
                renderer = RefGpuRenderer(adapterInfo: pair.adapter, offscreenFormat: .linear, render: pair.render)
            case .failure(let error):
                return .failure(error)
            }
        } else {
            switch OracleGPU.probeSystemAdapter() {
            case .success(let info):
                renderer = RefGpuRenderer(adapterInfo: info, offscreenFormat: .linear, render: nil)
            case .failure(let error):
                return .failure(error)
            }
        }
        if logAdapter {
            let info = renderer.adapterInfo
            let compositeTol = renderer.compositeTolerance()
            let hexVendor = String(format: "0x%04x", info.vendor)
            let line = "reference adapter: \(info.name) (\(info.backend.rawValue), vendor=\(hexVendor)) single_tolerance=\(defaultTolerance) composite_tolerance=\(compositeTol)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        return .success(renderer)
    }

    /// Like `tryNew()`, for tests: returns `nil` (printing the standard skip line) when no
    /// adapter exists and `RUNE_ALLOW_NO_GPU=1` is set; traps otherwise (matches `GpuRenderer::test_new`).
    #if !os(WASI)
    public static func testNew(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        logAdapter: Bool = true,
        tryCreate: (() -> Result<RefGpuRenderer, RefGpuRendererError>)? = nil
    ) -> RefGpuRenderer? {
        let result = tryCreate?() ?? tryNew(logAdapter: logAdapter)
        switch result {
        case .success(let renderer):
            return renderer
        case .failure(let error):
            if OracleGPU.allowNoGpu(environment: environment) {
                let line = "skipped: \(error.message) (RUNE_ALLOW_NO_GPU=1)\n"
                FileHandle.standardError.write(Data(line.utf8))
                return nil
            }
            fatalError("a GPU adapter for RefGpuRenderer: \(error.message)")
        }
    }
    #endif

    public func compositeTolerance() -> UInt8 {
        OracleGPU.compositeTolerance(for: adapterInfo)
    }

    /// Tolerance for `scene`: `defaultTolerance` (2) for a single draw, and
    /// `compositeTolerance()` when several draws can blend into a pixel.
    public func sceneTolerance(_ scene: OracleScene) -> UInt8 {
        OracleGPU.sceneTolerance(for: scene, adapter: adapterInfo)
    }

    /// Tolerance for `RefScene`: `defaultTolerance` (2) for a single draw, and
    /// `compositeTolerance()` when several draws can blend into a pixel.
    public func sceneTolerance(_ scene: RefScene) -> UInt8 {
        OracleGPU.sceneTolerance(for: scene, adapter: adapterInfo)
    }

    /// Validates `scene` and invokes the registered GPU render backend.
    public func render(_ scene: OracleScene) throws -> [UInt8] {
        try scene.validate()
        guard let renderHandler else {
            throw RefGpuRendererError("no GPU render backend registered on RefGpuRenderer")
        }
        return try renderHandler(scene)
    }
}

/// Canonical 16-seed BLAKE3 golden corpus matching upstream `crates/rune-ref/goldens.json`
/// (updated in #1626 for per-corner blurred inset shadows from #1573).
public enum OracleGoldens: Sendable {
    public static let canonical: [(seed: UInt64, hash: String)] = [
        (0, "36f6aefc4d7c36910ee798986eb39062edc40385728f9aefe9c11b665daa1478"),
        (1, "270fb4349cc80c4eaa97e9dd4346f91cbd6fad2e235d0983cd6fd466e54e0675"),
        (2, "146ccdad62888e39c5ccbc07d8ce81c0d493505be05e11cf7ecf9daed79c562c"),
        (3, "4c768398c7899a038e6ea5890112819b118e2df31175c9ca9fbaf95712782818"),
        (4, "2f1dd0f326dbf98c5bd57d06adae49f2c819a3cdffc9e5f75651755ee1139aa4"),
        (5, "dcdbd7d410d5aa542330a9ab2f6ab7ebc202ea653b268d34c2aab52de9d61cb8"),
        (6, "9001ab24ecfe59e3f6716e06a95027a985579e0bacdfdda36400b49452cef6d1"),
        (7, "78290e903e0118a05b31fecb54cc5c07db82482a472122b559cc0088132174a9"),
        (8, "6cffd2911ab5b6c5dbba4add0da485a9a9fc7f950255f956577b8329fb6e9f96"),
        (9, "6cd2ce35b8e65974076ccd4786790a276af8cad938ef0f315be86a87d195c0c5"),
        (10, "385a43a7a3d8a30b37cc94e1e7461f3187fa28a5a9bdbafd0117e20d0ed2c643"),
        (11, "bcaa61b24c81b9da4464ea5f91d13dc4881bcec9f93861569fecfd667e473bc6"),
        (12, "71c9655fb9dac08bcbc6b1eb149b445b73e48181d1227e1cdcd2697dd0bb7a91"),
        (13, "53f94e20b8c20f78238b5795b82a8c3feea5aa0af7f00f861416ab82bc83c7b2"),
        (14, "0a30968ea59e2275de0c5eb745468ff5c9ec20b02937b4483092ed83fe4526a4"),
        (15, "e42a98b4aba1b188c6579c9f2b2b5fa1a292b166ecf27c0a9f62cd40f9eec26e"),
    ]
}
