import Foundation

/// A texture requested for one output frame. The index starts at zero even
/// when a script seeks to a nonzero start time.
public struct GpuFrameRequest: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let scale: Float
    public let index: Int
    public let timeS: Double
    public let format: GpuTextureFormat
    public let color: SurfaceColorInfo
    public let requiredUsage: GpuTextureUsage

    public var size: (Int, Int) { (width, height) }
    public var needsCopySrc: Bool { requiredUsage.contains(.copySrc) }

    public init(width: Int, height: Int, scale: Float, index: Int, timeS: Double,
                format: GpuTextureFormat, color: SurfaceColorInfo, requiredUsage: GpuTextureUsage) {
        self.width = width
        self.height = height
        self.scale = scale
        self.index = index
        self.timeS = timeS
        self.format = format
        self.color = color
        self.requiredUsage = requiredUsage
    }

    func validate(_ texture: GpuFrameTexture, on device: GpuFrameDevice) throws {
        let message = "GpuFrameSink.acquire returned"
        guard texture.device === device else {
            throw ToolingError.invalidArgument("\(message) a texture from another device for frame \(index)")
        }
        guard texture.width == width, texture.height == height else {
            throw ToolingError.invalidArgument("\(message) \(texture.width)x\(texture.height) for frame \(index), expected \(width)x\(height)")
        }
        guard texture.format == format else {
            throw ToolingError.invalidArgument("\(message) \(texture.format) for frame \(index), expected \(format)")
        }
        let missing = requiredUsage.subtracting(texture.usage)
        guard missing.isEmpty else {
            throw ToolingError.invalidArgument("GpuFrameSink.acquire texture for frame \(index) is missing required usage \(missing)")
        }
    }
}

/// A completed texture. A consumer may retain or recycle the texture after
/// this callback. GL texture access must stay on the capture thread.
public struct CapturedGpuFrame {
    public let request: GpuFrameRequest
    public let texture: GpuFrameTexture
    public var width: Int { request.width }
    public var height: Int { request.height }
    public var scale: Float { request.scale }
    public var index: Int { request.index }
    public var timeS: Double { request.timeS }
    public var format: GpuTextureFormat { request.format }
    public var color: SurfaceColorInfo { request.color }
    public var size: (Int, Int) { request.size }
    public func intoTexture() -> GpuFrameTexture { texture }
}

/// A pull-based headless consumer. All callbacks run on the capture thread.
/// Supply a texture on the given device that satisfies the requested usage.
/// An error aborts the run. Only successful, nonempty captures call finish.
public protocol GpuFrameSink: Sendable {
    func format() -> GpuTextureFormat?
    func encode() -> CaptureEncode
    func acquire(_ device: GpuFrameDevice, request: GpuFrameRequest) throws -> GpuFrameTexture
    func beforeSubmit(_ encoder: GpuFrameCommands, request: GpuFrameRequest) throws
    func onComplete(_ frame: CapturedGpuFrame) throws
    func finish() throws
}

public extension GpuFrameSink {
    func format() -> GpuTextureFormat? { nil }
    func encode() -> CaptureEncode { .native }
    func beforeSubmit(_ encoder: GpuFrameCommands, request: GpuFrameRequest) throws {}
    func finish() throws {}
}

public extension App {
    /// Lend GPU textures to a headless capture. This can run alongside a
    /// CPU frame sink, still images, a strip, or an encoded movie.
    /// A HeadlessStepper waits for completion of each borrowed target before
    /// returning. A native GPU-only sink avoids CPU readback by default.
    func gpuFrameSink(_ sink: any GpuFrameSink) -> Self {
        var copy = self
        copy.gpuFrameSinkHook = sink
        return copy
    }
}
