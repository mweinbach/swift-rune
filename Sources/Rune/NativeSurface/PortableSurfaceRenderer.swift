#if canImport(CRuneGL) && !canImport(Metal)
import CRuneGL
import Foundation

/// A standalone video pass for a desktop OpenGL 3.3 or GLES 3 context.
/// Keep the context current through construction, submission and teardown.
/// Bind the target framebuffer and viewport before drawing. Each draw sets
/// the program, VAO, blend operation and textures on units zero and one.
public final class SurfaceRenderer {
    private struct Prepared {
        var surface: NativeSurface
        var image: ImportedSurface
        var uniforms: RuneGLSurfaceDraw
        var viewport: SIMD4<Float>
        var drawn = false
        var isolated = false
        var punch = false
    }

    private var draws: [Prepared] = []
    private var importer: SurfaceImporter
    private var context: OpenGLSurfaceContext
    private let isGLES: Bool
    private var punched: Set<UInt> = []
    public var srgbBlend: Bool
    public private(set) var edrHeadroom: Float = 1

    public convenience init(glResolver: RuneGLPlaneResolve, isGLES: Bool, srgbBlend: Bool = true) throws {
        try self.init(importer: SurfaceImporter(glResolver: glResolver), isGLES: isGLES, srgbBlend: srgbBlend)
    }

    /// Reuse a compositor's direct imports, including any pending submission.
    public init(importer: consuming SurfaceImporter, isGLES: Bool, srgbBlend: Bool = true) throws {
        guard let gl = importer.gl else {
            throw NativeSurfaceError.importFailed("The surface renderer needs an OpenGL importer")
        }
        self.importer = importer
        self.context = gl
        self.isGLES = isGLES
        self.srgbBlend = srgbBlend
        try configure(gl)
    }

    private func configure(_ gl: OpenGLSurfaceContext) throws {
        try gl.configure(isGLES: isGLES, vertex: PortableGLRenderer.bundledShader("surface.vert"),
                         fragment: PortableGLRenderer.bundledShader("surface.frag"))
    }

    /// Both importers must refer to the same current context. Complete any
    /// previous draws before switching to another cache.
    public func adoptImporter(_ replacement: consuming SurfaceImporter) throws {
        guard let gl = replacement.gl else {
            throw NativeSurfaceError.importFailed("Cannot adopt a software importer into a GL renderer")
        }
        if replacement === importer { return }
        try configure(gl)
        if draws.contains(where: { $0.drawn }) { submit() }
        draws.removeAll(keepingCapacity: true)
        importer = replacement
        context = gl
    }

    var surfaceDamage = NativeSurfaceDamageTracker()
    public var hasPendingSubmit: Bool { importer.hasPendingSubmit }
    public var count: Int { draws.count }
    public var isEmpty: Bool { draws.isEmpty }
    public var drawsNothing: Bool { draws.isEmpty && !importer.hasPendingSubmit }
    public var hasPendingCompletions: Bool { importer.hasPendingCompletions }
    internal var uniformWrites: UInt64 { context.uniformWrites }

    public func setSRGBBlend(_ enabled: Bool) { srgbBlend = enabled }
    public func setEDRHeadroom(_ value: Float) { edrHeadroom = SurfaceHDR.sanitizeHeadroom(value) }

    public func residency() -> ImportResidency { importer.residency() }
    public func trimUnused() { importer.trimUnused() }

    public func surfaceTexture(for surface: NativeSurface) throws -> ImportedSurface? {
        try importer.import(surface)
    }

    public func surfaceExternalTexture(for surface: NativeSurface,
                                       options: ExternalTextureOptions = .init()) throws -> ExternalSurface? {
        try importer.importExternal(surface, options: options)
    }

    /// Clear the window by each selected video's coverage to reveal its
    /// independent layer underneath. Isolated passes always draw the pixels.
    public func setPunched(_ keys: [UInt]) { punched = Set(keys) }

    public func drewIsolated(_ key: UInt) -> Bool? {
        draws.first { $0.surface.key == key }?.isolated
    }

    /// Latch each source exactly once so multiple placements cannot show
    /// different revisions, even if decoding continues concurrently.
    public func prepare(draws input: [SurfaceDraw], viewport: (UInt32, UInt32),
                        floatingPointTarget: Bool = false) throws {
        draws.removeAll(keepingCapacity: true)
        var placed = Set<UInt>()
        var shots = [UInt: ImportedSurface]()
        var tracked: [TrackedSurfaceDraw] = []
        tracked.reserveCapacity(input.count)
        let target = SIMD4<Float>(Float(viewport.0), Float(viewport.1), 0, 0)
        let headroom: Float = floatingPointTarget && !srgbBlend ? edrHeadroom : 1
        defer { importer.retainGLPlacements(placed) }
        for draw in input where draw.rect.z > 0 && draw.rect.w > 0 {
            let key = draw.surface.key
            if placed.insert(key).inserted {
                shots[key] = try importer.importSurface(draw.surface, placement: true)
            }
            guard let image = shots[key], let frame = image.capturedFrame else { continue }
            var uniforms = PortableGLSurfaces.prepare(draw, frame: frame, mirrored: image.mirrored,
                                                      srgbBlend: srgbBlend, token: image.revision)
            uniforms.key = image.revision
            if headroom > 1 {
                let hdr = SurfaceHDR.uniform(transfer: frame.color.transfer, peakNits: frame.hdrPeakNits,
                                             headroom: headroom)
                uniforms.hdr = (hdr.x, hdr.y, hdr.z, hdr.w)
            }
            tracked.append(TrackedSurfaceDraw(draw, frame: frame, revision: image.revision,
                                              mirrored: image.mirrored, punch: punched.contains(key), viewport: viewport))
            draws.append(Prepared(surface: draw.surface, image: image, uniforms: uniforms,
                                  viewport: target, punch: punched.contains(key)))
        }
        surfaceDamage.update(tracked, srgb: srgbBlend, headroom: headroom, viewport: viewport)
        context.timer?.begin(observed: draws.contains { $0.surface.isObserved })
    }

    public func beforeInstance(at index: Int) -> UInt32 { draws[index].uniforms.before_instance }

    /// Shift the target origin without shifting the screen-space UVs or clip.
    public func target(index: Int, bounds: SIMD4<Float>) {
        guard draws.indices.contains(index) else { return }
        draws[index].viewport = SIMD4(bounds.z, bounds.w, bounds.x, bounds.y)
    }

    public func draw(index: Int, blend: SurfaceBlend = .sourceOver) throws {
        try encode(index: index, blend: blend == .plusLighter ? 1 : 0)
    }

    public func drawMain(index: Int, blend: SurfaceBlend = .sourceOver) throws {
        guard draws.indices.contains(index) else { return }
        try encode(index: index, blend: draws[index].punch ? -1 : (blend == .plusLighter ? 1 : 0))
    }

    public func drawIsolated(index: Int, blend: SurfaceBlend = .sourceOver) throws {
        guard draws.indices.contains(index) else { return }
        draws[index].isolated = true
        try draw(index: index, blend: blend)
    }

    private func encode(index: Int, blend: Int32) throws {
        guard draws.indices.contains(index) else { return }
        let prepared = draws[index]
        do {
            try context.draw(prepared.uniforms, viewport: prepared.viewport, blend: blend)
            draws[index].drawn = true
        } catch {
            prepared.surface.setLastError(String(describing: error))
            throw error
        }
    }

    /// Insert a completion fence for the actual draw calls and any direct
    /// texture users. No synchronous GPU readback is needed.
    public func submit() {
        var frames: [(NativeSurface, ImportedSurface)] = []
        for i in draws.indices where draws[i].drawn {
            frames.append((draws[i].surface, draws[i].image))
            draws[i].drawn = false
        }
        importer.submitGL(frames)
        markFrameCommitted()
    }

    public func noteFrameSubmitted() {
        markFrameCommitted()
        importer.noteFrameSubmitted()
    }

    @discardableResult
    public func pollCompletions() -> Bool { importer.pollCompletions() }

    public func clear() {
        if draws.contains(where: { $0.drawn }) { submit() }
        draws.removeAll(keepingCapacity: true)
        importer.clear()
        surfaceDamage = NativeSurfaceDamageTracker()
    }
}
#endif
