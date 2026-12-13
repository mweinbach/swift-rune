import RuneRef
#if os(Windows) || os(Linux)
import CRuneGL
#endif

/// The result of a native compositor turn that ran without acquiring a window surface.
public struct OffscreenUpdate: Equatable, Sendable {
    /// Request an ordinary draw when the window is visible.
    public var redraw: Bool
    /// The window's renderer consumed uploads or atlas changes. Discard any retained
    /// presentation so the next onscreen frame repaints the whole window.
    public var usedWindowRenderer: Bool

    public init(redraw: Bool = false, usedWindowRenderer: Bool = false) {
        self.redraw = redraw
        self.usedWindowRenderer = usedWindowRenderer
    }
}

/// Access to the live window device during a compositor's offscreen wake. A borrowed
/// renderer expires when the callback returns. Keep device-dependent resources keyed
/// by deviceKey and discard them on releaseGpu().
public final class OffscreenGPU {
    public let deviceKey: DeviceKey
    public let adapter: DisplayGpuAdapter
    private(set) var used = false

    #if canImport(Metal)
    public private(set) weak var renderer: MetalRenderer?

    internal init(_ renderer: MetalRenderer) {
        self.renderer = renderer
        deviceKey = renderer.deviceKey
        adapter = DisplayGpuAdapter(backend: .metal, device: renderer.device.name)
    }
    #elseif os(Windows) || os(Linux)
    private weak var renderer: PortableGLRenderer?

    internal init(_ renderer: PortableGLRenderer) {
        self.renderer = renderer
        deviceKey = renderer.compositorDeviceKey
        adapter = renderer.adapter
    }

    /// Entry points for the window's current context during this callback.
    public var resolve: OpenGLCompositorTarget.ProcResolver? { renderer?.resolver }
    #else
    private init() { fatalError("A native window device is unavailable") }
    #endif

    internal func endWake() {
        #if canImport(Metal) || os(Windows) || os(Linux)
        renderer = nil
        #endif
    }

    public func gpuHandle() -> GpuHandle? {
        #if canImport(Metal)
        return renderer?.gpuHandle()
        #elseif canImport(CRuneGL) && (os(Windows) || os(Linux))
        guard renderer != nil, let handle = OpenGLDeviceAccess.current?.handle,
              handle.key == deviceKey, !handle.isLost else { return nil }
        return handle
        #else
        return nil
        #endif
    }

    internal func withDeviceAccess<R>(_ body: () throws -> R) rethrows -> R {
        #if canImport(CRuneGL) && !canImport(Metal) && (os(Windows) || os(Linux))
        if let renderer { return try renderer.deviceAccess.perform(body) }
        #endif
        return try body()
    }

    /// Prepare a frame using the same resident layers as an ordinary window draw.
    public func frame<State>(_ runtime: Runtime<State>, at time: Double) throws -> RenderFrame {
        #if canImport(Metal) || os(Windows) || os(Linux)
        if let renderer {
            used = true
            return renderer.frame(runtime, at: time)
        }
        #endif
        throw OffscreenRenderError.unavailable("The window renderer is unavailable outside its wake")
    }

    /// Draw and read back an RGBA frame without presenting or resizing the window.
    public func renderOffscreen(_ frame: RenderFrame) throws -> Frame {
        #if canImport(Metal)
        if let renderer {
            used = true
            return try renderer.renderOffscreen(frame)
        }
        #elseif os(Windows) || os(Linux)
        if let renderer {
            used = true
            return try renderer.withTemporaryFramebuffer(width: frame.width, height: frame.height) { pass, target in
                try renderer.draw(frame)
                return try Frame.readOffscreenGL(width: frame.width, height: frame.height) { output in
                    var error = [CChar](repeating: 0, count: 512)
                    return rune_gl_pass_read(pass, target, output.baseAddress, output.count, &error, 512) != 0
                }
            }
        }
        #endif
        throw OffscreenRenderError.unavailable("The window renderer is unavailable outside its wake")
    }

    public func renderRuntimeToOffscreen<State>(_ runtime: Runtime<State>, at time: Double = 0) throws -> Frame {
        try renderOffscreen(frame(runtime, at: time))
    }
}

#if canImport(CRuneOffscreenGL) || os(Windows) || os(Linux)
extension Frame {
    static func readOffscreenGL(
        width: Int, height: Int, read: (UnsafeMutableBufferPointer<UInt8>) -> Bool
    ) throws -> Frame {
        guard width > 0, height > 0, width <= Int.max / 4 / height else {
            throw OffscreenRenderError.capture("Invalid GL readback dimensions")
        }
        let stride = width * 4
        let rgba = try [UInt8](unsafeUninitializedCapacity: stride * height) { pixels, count in
            guard read(pixels) else {
                throw OffscreenRenderError.capture("Cannot read the offscreen GL framebuffer")
            }
            count = pixels.count
            guard height > 1, let bytes = pixels.baseAddress else { return }
            try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: stride) { row in
                guard let rowStart = row.baseAddress else {
                    throw OffscreenRenderError.capture("Cannot allocate a row for GL framebuffer readback")
                }
                for y in 0..<(height / 2) {
                    let top = bytes.advanced(by: y * stride)
                    let bottom = bytes.advanced(by: (height - 1 - y) * stride)
                    rowStart.update(from: top, count: stride)
                    top.update(from: bottom, count: stride)
                    bottom.update(from: rowStart, count: stride)
                }
            }
        }
        return Frame(width: width, height: height, rgba: rgba)
    }
}
#endif
