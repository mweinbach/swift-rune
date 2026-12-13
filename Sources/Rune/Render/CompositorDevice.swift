#if canImport(Metal)
import Metal
#endif
#if canImport(CRuneGL)
import CRuneGL
#endif

/// Native instance borrowed for the compositor callback. OpenGL objects must
/// be used on the current drawing thread before the callback returns.
public enum CompositorInstance {
    case openGL(OpenGLCompositorTarget)
    #if canImport(Metal)
    case metal(device: MTLDevice, queue: MTLCommandQueue)
    #endif
}

extension CompositorFrame {
    #if canImport(CRuneGL)
    /// Schedules a byte write on the current GL context. Rejects stale
    /// frames, mapped buffers, and writes beyond the allocated storage.
    @discardableResult
    public func writeBuffer(_ buffer: UInt32, offset: Int = 0, bytes: UnsafeRawPointer, length: Int) -> Bool {
        guard isActiveFrame, let renderer = openGLRenderer, let handle = renderer.handle,
              offset >= 0, length > 0 else { return false }
        return rune_gl_compositor_write_buffer(handle, renderer.resolver, buffer, offset, bytes, length) != 0
    }
    #endif

    /// Access the current instance without creating a separate graphics context.
    public func instance() -> CompositorInstance? {
        guard isActiveFrame else { return nil }
        if let openGL { return .openGL(openGL) }
        #if canImport(Metal)
        if let device, let commandQueue { return .metal(device: device, queue: commandQueue) }
        #endif
        return nil
    }

    /// The actual presenting adapter. A standalone frame may have no device.
    public func adapter() -> DisplayGpuAdapter? {
        guard isActiveFrame else { return nil }
        #if canImport(CRuneGL)
        if let openGLRenderer { return openGLRenderer.adapter }
        #endif
        #if canImport(Metal)
        if let device { return .init(backend: .metal, device: device.name) }
        #endif
        return nil
    }

    /// Import the most recent immutable surface image for a compositor pass.
    /// A source without a published image returns nil. The renderer keeps
    /// producer waits and plane storage alive through command completion.
    public func surfaceTexture(for surface: NativeSurface) throws -> ImportedSurface? {
        guard isActiveFrame else { throw CompositorError.expiredFrame }
        #if canImport(Metal)
        if let renderer, let commandBuffer {
            return try renderer.importCompositorSurface(surface, format: pixelFormat, commandBuffer: commandBuffer)
        }
        #elseif canImport(CRuneGL)
        if let renderer = openGLRenderer { return try renderer.importCompositorSurface(surface) }
        #endif
        throw CompositorError.effectPassUnavailable
    }
}

#if canImport(CRuneGL)
extension PortableGLRenderer {
    /// The owner makes the draw context current and submits after its final use.
    func importCompositorSurface(_ surface: NativeSurface) throws -> ImportedSurface? {
        guard handle != nil else { throw CompositorError.effectPassUnavailable }
        let importer = try compositorImporter ?? SurfaceImporter(glResolver: resolver)
        compositorImporter = importer
        return try importer.import(surface)
    }
}
#endif
