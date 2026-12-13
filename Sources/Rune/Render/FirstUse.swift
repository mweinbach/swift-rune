import Foundation
#if canImport(CRuneGL)
import CRuneGL
#endif
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Same stable 128-bit prefix as the builtin WGSL table, including on CRLF checkouts.
public func builtinWgslHash(_ source: String) -> String { MetalShaderSourceID(source).short }

/// Diagnostic shader builds are uncoupled from the renderer's on-demand
/// effect state. A successful probe never marks an effect as visible.
private enum FirstUse: String, CaseIterable {
    case backdropBlur = "backdrop_blur"
    case layerBlur = "layer_blur"
    case blurAtlas = "blur_atlas"
    case video, alpha

    static func measure(_ build: (Self) throws -> Void) rethrows -> [(String, Double)] {
        let clock = ContinuousClock()
        return try allCases.map { name in
            let start = clock.now
            try build(name)
            let elapsed = (clock.now - start).components
            return (name.rawValue, Double(elapsed.seconds) * 1e3 + Double(elapsed.attoseconds) * 1e-15)
        }
    }
}

#if canImport(Metal) && canImport(QuartzCore)
extension MetalRenderer {
    public func makeBackdropBlur() throws {
        _ = try BackdropBlurPass(device: device)
    }

    public func makeLayerBlur() throws {
        _ = try LayerBlurPipeline(device: device, pixelFormat: renderEngine.layersPool.layerFormat)
    }

    public func makeBlurAtlas(format: MTLPixelFormat = .bgra8Unorm_srgb) throws {
        try MetalBlurAtlas().warm(device: device, format: renderEngine.layersPool.layerFormat, root: format)
    }

    public func makeStraightAlpha(_ format: GpuTextureFormat = .bgra8UnormSrgb) throws {
        _ = try GpuFrameConversion.makeMetalPipeline(device, format: format)
    }

    /// Time construction of each optional pipeline on this device without
    /// changing the window's warm-up schedule or taking an extra drawable.
    public func firstUseMs() throws -> [(String, Double)] {
        try FirstUse.measure { name in
            switch name {
            case .backdropBlur: try makeBackdropBlur()
            case .layerBlur: try makeLayerBlur()
            case .blurAtlas: try makeBlurAtlas()
            case .video: _ = try SurfaceRenderer(device: device)
            case .alpha: try makeStraightAlpha()
            }
        }
    }

    public var precompiledMisses: Int? { PrecompiledMetallib.precompiledMissCount }
}
#endif

#if canImport(CRuneGL)
extension PortableGLRenderer {
    func firstUseMs() throws -> [(String, Double)] {
        guard handle != nil else { throw RenderError("Rune GL renderer is closed") }
        var error = [CChar](repeating: 0, count: 2048)
        let capacity = error.count
        func failure() -> RenderError {
            RenderError(String(decoding: error.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
        }
        guard let pass = rune_gl_pass_open(resolver, &error, capacity) else { throw failure() }
        defer { rune_gl_pass_close(pass) }
        func link(_ vertex: String, _ fragment: String, define: String = "") throws {
            let vs = try define + shaderSource(vertex), fs = try define + shaderSource(fragment)
            guard let program = rune_gl_pass_program(pass, vs, fs, &error, capacity) else { throw failure() }
            rune_gl_pass_delete_program(pass, program)
        }
        return try FirstUse.measure { name in
            switch name {
            // GL uses the same program for the two blur kernels. Each
            // measurement still performs an independent link or cache load.
            case .backdropBlur, .layerBlur: try link("fullscreen.vert", "frame_blur.frag")
            case .blurAtlas: try link("frame.vert", "frame.frag", define: "#define RUNE_BLUR_ATLAS 1\n")
            case .video: try link("surface.vert", "surface.frag")
            case .alpha:
                let program = try GpuFrameConversion.makeGLProgram(pass)
                rune_gl_pass_delete_program(pass, program)
            }
        }
    }
}
#endif

extension OffscreenGPURenderer {
    /// Measure the first workload-specific pipelines on this renderer. Times
    /// in milliseconds include a precompiled-library or driver cache hit.
    public func firstUseMs() throws -> [(String, Double)] {
        #if canImport(Metal) && canImport(QuartzCore)
        return try metal.firstUseMs()
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        return try gl.firstUseMs()
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    /// Number of runtime fallbacks to source on the precompiled Metal path.
    /// Other backends do not consume Metal libraries.
    public var precompiledMisses: Int? {
        #if canImport(Metal) && canImport(QuartzCore)
        metal.precompiledMisses
        #else
        nil
        #endif
    }
}
