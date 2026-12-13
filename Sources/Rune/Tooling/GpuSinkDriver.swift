import Foundation
import RuneRef

struct GpuFrameOutput {
    let draws: Int
    let frame: Frame?
    let wide: [UInt8]?
    let color: SurfaceColorInfo

    static func decode(_ raw: [UInt8], width: Int, height: Int, draws: Int, format: GpuTextureFormat,
                       srgbBlend: Bool, encode: CaptureEncode, transparent: Bool, wide: Bool) -> GpuFrameOutput {
        let decoded = DecodedCaptureFrame(raw: raw, format: format, premultiplied: true, srgbBlend: srgbBlend,
                                          encode: encode, needRGBA8: true, needRGBA16: wide)
        let frame = decoded.rgba8.map { rgba -> Frame in
            var bytes = rgba
            if transparent && !GpuCapturePlan.isHighDepth(format) {
                DragImage.toStraightRGBA(&bytes, bgra: false, srgbTarget: !srgbBlend)
            }
            return Frame(width: width, height: height, rgba: bytes)
        }
        return GpuFrameOutput(draws: draws, frame: frame, wide: decoded.rgba16LE, color: decoded.color)
    }
}

/// A bounded FIFO owns the targets until their submission fences signal. The
/// consumer sees completions in frame order even if the GPU retires several
/// submissions between calls.
final class GpuSinkDriver {
    private struct Pending {
        let commands: GpuFrameCommands
        let frame: CapturedGpuFrame
    }
    typealias Draw = (GpuFrameCommands, GpuFrameTexture) throws -> Int

    /// Query the sink once before renderer setup. Explicit formats and HDR
    /// conversions win over the stepper's default working format.
    struct Destination {
        let sink: any GpuFrameSink
        let requested: GpuTextureFormat?
        let encode: CaptureEncode

        init(_ sink: any GpuFrameSink, pixelFormat: HeadlessPixelFormat? = nil) {
            self.sink = sink
            let requested = sink.format()
            self.encode = sink.encode()
            self.requested = requested ?? (pixelFormat == .linearRGBA16F && !encode.isHDR ? .rgba16Float : nil)
        }

        func plan(srgbBlend: Bool) throws -> GpuCapturePlan {
            try GpuCapturePlan(requested: requested, encode: encode, srgbBlend: srgbBlend)
        }
    }

    let device: GpuFrameDevice
    let encode: CaptureEncode
    private let sink: any GpuFrameSink
    private let requested: GpuTextureFormat?
    private let depth: Int
    private var pending = [Pending]()
    private var used = false
    private var conversion: GpuFrameConversion?
    private var overPass: GpuFrameConversion?
    private var overTexture: GpuFrameTexture?
    private var scratch: AlphaSurface?
    private(set) var plan: GpuCapturePlan

    convenience init(_ sink: any GpuFrameSink, renderer: OffscreenGPURenderer, srgbBlend: Bool, depth: Int = 3) throws {
        try self.init(Destination(sink), renderer: renderer, srgbBlend: srgbBlend, depth: depth)
    }

    init(_ destination: Destination, renderer: OffscreenGPURenderer, srgbBlend: Bool, depth: Int) throws {
        self.sink = destination.sink
        self.depth = max(1, depth)
        self.requested = destination.requested
        self.encode = destination.encode
        self.plan = try destination.plan(srgbBlend: srgbBlend)
        self.device = try GpuFrameDevice(renderer)
    }

    func reblend<State>(_ runtime: Runtime<State>) throws {
        let next = try GpuCapturePlan(requested: requested, encode: encode, srgbBlend: runtime.srgbBlend)
        if next != plan {
            try drain()
            scratch = nil
            conversion = nil
            overPass = nil
            plan = next
        }
        if runtime.srgbBlend != next.srgbBlend { runtime.setSrgbBlend(next.srgbBlend) }
    }

    private func pop(wait: Bool) throws -> Bool {
        guard let front = pending.first, try front.commands.complete(wait: wait) else { return false }
        pending.removeFirst()
        try sink.onComplete(front.frame)
        return true
    }

    func poll() throws {
        while try pop(wait: false) {}
    }

    func drain() throws {
        while try pop(wait: true) {}
    }

    func finish() throws {
        try drain()
        if used {
            used = false
            try sink.finish()
        }
    }

    private func acquire(width: Int, height: Int, scale: Float, index: Int, time: Double,
                         readback: Bool, shutter: Bool) throws -> CapturedGpuFrame {
        try poll()
        while pending.count >= depth { _ = try pop(wait: true) }
        var usage: GpuTextureUsage = .renderAttachment
        if !plan.needsHDRPass {
            if shutter { usage.insert(.copyDst) }
            else if readback { usage.insert(.copySrc) }
        }
        let request = GpuFrameRequest(
            width: width, height: height, scale: scale, index: index, timeS: time, format: plan.sinkFormat,
            color: encode.colorInfo(plan.sinkFormat, srgbBlend: plan.srgbBlend), requiredUsage: usage
        )
        let texture = try sink.acquire(device, request: request)
        try request.validate(texture, on: device)
        guard !pending.contains(where: { $0.frame.texture === texture }) else {
            throw ToolingError.invalidArgument("GpuFrameSink.acquire returned a texture still in flight for frame \(index)")
        }
        used = true
        return CapturedGpuFrame(request: request, texture: texture)
    }

    func submit(_ commands: GpuFrameCommands, frame: CapturedGpuFrame) throws {
        try commands.withSubmissionAccess { try sink.beforeSubmit(commands, request: frame.request) }
        try commands.commit()
        pending.append(Pending(commands: commands, frame: frame))
    }

    private func intermediate(_ width: Int, _ height: Int) throws -> GpuFrameTexture {
        if let scratch, scratch.format == plan.renderFormat {
            try scratch.resize((width, height))
            return scratch.texture
        }
        let next = try AlphaSurface(device: device, format: plan.renderFormat, size: (width, height))
        scratch = next
        return next.texture
    }

    private func convert(_ commands: GpuFrameCommands, from source: GpuFrameTexture, straight: Bool) throws {
        if straight, case .native = encode, let scratch, scratch.texture === source,
           scratch.format == plan.sinkFormat {
            try scratch.draw(commands)
            return
        }
        let pass = try conversion ?? GpuFrameConversion(device: device, format: plan.sinkFormat)
        conversion = pass
        try pass.encode(commands, from: source, encode: encode, straight: straight)
    }

    /// Overlay the input layer in the same submission as the app. The
    /// consumer can lend a render-only texture even with --keys or --pointer.
    func paint(_ overlay: HeadlessInputOverlay, using commands: GpuFrameCommands,
               into target: GpuFrameTexture) throws {
        guard let layer = try overlay.texture() else { return }
        let texture: GpuFrameTexture
        if let overTexture, overTexture.width == layer.width, overTexture.height == layer.height {
            texture = overTexture
        } else {
            texture = try device.makeTexture(width: layer.width, height: layer.height,
                                             format: .rgba8Unorm, usage: [.copyDst, .textureBinding])
            overTexture = texture
        }
        try commands.upload(layer.rgba, into: texture)
        let pass = try overPass ?? GpuFrameConversion(device: device, format: plan.renderFormat, over: true)
        overPass = pass
        try pass.encode(commands, from: texture, into: target, encode: .native, straight: false)
    }

    /// Native sink-only frames render directly into the borrowed texture.
    /// Conversion passes use a reusable, readable intermediate instead.
    func renderTarget(width: Int, height: Int, scale: Float, index: Int, time: Double,
                      readback: Bool, separate: Bool) throws -> (CapturedGpuFrame, GpuFrameTexture) {
        let acquired = try acquire(width: width, height: height, scale: scale, index: index,
                                   time: time, readback: readback, shutter: false)
        let source = plan.needsHDRPass || separate ? try intermediate(width, height) : acquired.texture
        return (acquired, source)
    }

    func resolveTarget(_ commands: GpuFrameCommands, source: GpuFrameTexture, transparent: Bool) throws {
        if commands.target !== source { try convert(commands, from: source, straight: transparent) }
    }

    func render(
        width: Int, height: Int, scale: Float, index: Int, time: Double, transparent: Bool,
        readback: Bool, wide: Bool, preview: Bool, captureRequested: Bool = false,
        recording: (HeadlessRecording, HeadlessGpuCapture)? = nil,
        draw: Draw
    ) throws -> GpuFrameOutput {
        let (acquired, source) = try renderTarget(
            width: width, height: height, scale: scale, index: index, time: time,
            readback: readback || captureRequested, separate: transparent || (preview && !readback)
        )
        let commands = try GpuFrameCommands(acquired.texture)
        let draws = try draw(commands, source)
        try resolveTarget(commands, source: source, transparent: transparent)
        if !readback && !preview {
            try submit(commands, frame: acquired)
            return GpuFrameOutput(draws: draws, frame: nil, wide: nil, color: acquired.color)
        }
        let beforeCommit = {
            try commands.withSubmissionAccess { try self.sink.beforeSubmit(commands, request: acquired.request) }
        }
        if let (stream, tag) = recording {
            try stream.submit(commands, source: source, capture: tag, transparent: transparent,
                              srgbBlend: plan.srgbBlend, encode: encode, beforeCommit: beforeCommit)
            pending.append(Pending(commands: commands, frame: acquired))
            return GpuFrameOutput(draws: draws, frame: nil, wide: nil, color: acquired.color)
        }
        let read = try GpuReadbackRing<Void>(source, depth: 1)
        try read.submit(commands, source: source, tag: (), beforeCommit: beforeCommit)
        pending.append(Pending(commands: commands, frame: acquired))
        guard let (_, raw) = try read.popRaw(wait: true) else {
            throw OffscreenRenderError.capture("Cannot complete a GPU frame readback")
        }
        return GpuFrameOutput.decode(raw, width: width, height: height, draws: draws, format: plan.renderFormat,
                                     srgbBlend: plan.srgbBlend, encode: encode, transparent: transparent, wide: wide)
    }

    /// Temporal exposures accumulate in linear light, before any transfer encoding.
    func sample(width: Int, height: Int, exposure: inout ShutterAccumulator, draw: Draw) throws -> Int {
        if exposure.sampleCount == 0 || exposure.width != width || exposure.height != height {
            exposure.begin(width: width, height: height)
        }
        let texture = try intermediate(width, height)
        let commands = try GpuFrameCommands(texture)
        let draws = try draw(commands, texture)
        try commands.commit()
        try commands.complete(wait: true)
        exposure.accumulateRaw(try texture.readRaw(), format: plan.renderFormat,
                               premultiplied: true, srgbBlend: plan.srgbBlend)
        return draws
    }

    /// The stepper has resolved its CPU frame already. Let it upload the
    /// exposure without producing a second copy of the same sRGB image.
    @discardableResult
    func uploadExposure(_ exposure: ShutterAccumulator, scale: Float, index: Int, time: Double,
                        transparent: Bool, straightBytes: [UInt8]? = nil) throws -> SurfaceColorInfo {
        let acquired = try acquire(width: exposure.width, height: exposure.height, scale: scale,
                                   index: index, time: time, readback: false, shutter: true)
        let commands = try GpuFrameCommands(acquired.texture)
        let source = plan.needsHDRPass ? try intermediate(exposure.width, exposure.height) : acquired.texture
        let bytes = (transparent ? straightBytes : nil) ?? exposure.resolveTargetBytes(
            format: plan.renderFormat, premultiplied: !transparent, srgbBlend: plan.srgbBlend
        )
        try commands.upload(bytes, into: source)
        if plan.needsHDRPass { try convert(commands, from: source, straight: false) }
        try submit(commands, frame: acquired)
        return acquired.color
    }

    func submitExposure(_ exposure: ShutterAccumulator, scale: Float, index: Int, time: Double,
                        transparent: Bool, wide: Bool) throws -> GpuFrameOutput {
        let color = try uploadExposure(exposure, scale: scale, index: index, time: time, transparent: transparent)
        return GpuFrameOutput(draws: 0, frame: exposure.frame(),
                              wide: wide && GpuCapturePlan.isHighDepth(plan.renderFormat)
                                  ? exposure.resolveRGBA64LE(encode: encode) : nil,
                              color: color)
    }
}
