// crates/rune/src/tooling/headless/capture.rs, record.rs
import Foundation
import RuneRef

/// Record GPU output without waiting for each frame's transfer. The public
/// GPU sink can return a texture to its pool once its own fence signals. The
/// independent staging slot keeps those pixels until the writer takes them.
final class HeadlessRecording {
    private struct Tag {
        let index: Int
        let time: Double
        let sample: Bool
        let foreground: Frame?
        let srgbBlend: Bool
        let lights: [[Float]]?
        let transparent: Bool
        let wide: Bool
        let encode: CaptureEncode
    }

    let device: GpuFrameDevice
    private var texture: GpuFrameTexture?
    private var ring: GpuReadbackRing<Tag>?
    private var completed = [(Tag, GpuFrameOutput)]()
    private var latest: (Int, Frame)?
    private let outputs: HeadlessOutputs

    private init(device: GpuFrameDevice, outputs: HeadlessOutputs) {
        self.device = device
        self.outputs = outputs
    }

    static func make(_ renderer: OffscreenGPURenderer?, outputs: HeadlessOutputs,
                     driver: GpuSinkDriver?) throws -> HeadlessRecording? {
        guard outputs.requested, outputs.args.shutter?.isActive != true else { return nil }
        if let driver { return HeadlessRecording(device: driver.device, outputs: outputs) }
        guard let renderer else { return nil }
        return try HeadlessRecording(device: GpuFrameDevice(renderer), outputs: outputs)
    }

    func capture(
        _ existing: HeadlessGpuCapture?, scale: Float, index: Int, time: Double, sample: Bool,
        snapshot: Bool, first: Bool, overlay: HeadlessInputOverlay
    ) -> HeadlessGpuCapture? {
        // The snapshot and first-pixels paths sample the frame immediately.
        guard !snapshot, !(first && outputs.args.firstPixels) else { return existing }
        if var capture = existing {
            capture.companion = self
            return capture
        }
        return HeadlessGpuCapture(recording: self, scale: scale, index: index, time: time, sample: sample, overlay: overlay)
    }

    func submit(frame: RenderFrame, capture: HeadlessGpuCapture, transparent: Bool,
                draw: GpuSinkDriver.Draw) throws -> GpuFrameOutput {
        let format = frame.srgbBlend ? OFFSCREEN_FORMAT : OFFSCREEN_FORMAT_LINEAR
        if texture?.width != frame.width || texture?.height != frame.height || texture?.format != format {
            texture = try device.makeTexture(width: frame.width, height: frame.height, format: format,
                                             usage: [.renderAttachment, .copySrc])
        }
        guard let texture else { throw OffscreenRenderError.capture("Cannot prepare the recording target") }
        let commands = try GpuFrameCommands(texture)
        let draws = try draw(commands, texture)
        try submit(commands, source: texture, capture: capture, transparent: transparent,
                   srgbBlend: frame.srgbBlend, encode: .native, foreground: capture.overlay.texture())
        return GpuFrameOutput(draws: draws, frame: nil, wide: nil, color: .srgb)
    }

    private func pop(_ ring: GpuReadbackRing<Tag>, wait: Bool) throws -> (Tag, GpuFrameOutput)? {
        guard let (tag, raw) = try ring.popRaw(wait: wait) else { return nil }
        let frame = GpuFrameOutput.decode(raw, width: ring.width, height: ring.height, draws: 0, format: ring.format,
                                          srgbBlend: tag.srgbBlend, encode: tag.encode, transparent: tag.transparent,
                                          wide: tag.wide)
        return (tag, frame)
    }

    func submit(_ commands: GpuFrameCommands, source: GpuFrameTexture, capture: HeadlessGpuCapture,
                transparent: Bool, srgbBlend: Bool, encode: CaptureEncode, foreground: Frame? = nil,
                beforeCommit: () throws -> Void = {}) throws {
        if let previous = ring, previous.width != source.width || previous.height != source.height ||
            previous.format != source.format {
            while let entry = try pop(previous, wait: true) { completed.append(entry) }
            ring = nil
        }
        if ring == nil { ring = try GpuReadbackRing(source) }
        guard let ring else { throw OffscreenRenderError.capture("Cannot prepare the recording queue") }
        if ring.count == ring.depth, let entry = try pop(ring, wait: true) { completed.append(entry) }
        let tag = Tag(index: capture.index, time: capture.time, sample: capture.sample,
                      foreground: foreground, srgbBlend: srgbBlend, lights: capture.lights,
                      transparent: transparent, wide: capture.wide, encode: encode)
        try ring.submit(commands, source: source, tag: tag, beforeCommit: beforeCommit)
    }

    func deliver(clip: inout HeadlessClip, finish: Bool = false) throws {
        for (tag, frame) in completed { try deliver(frame, tag: tag, clip: &clip) }
        completed.removeAll(keepingCapacity: true)
        if let ring {
            while let (tag, frame) = try pop(ring, wait: finish) { try deliver(frame, tag: tag, clip: &clip) }
        }
    }

    private func deliver(_ output: GpuFrameOutput, tag: Tag, clip: inout HeadlessClip) throws {
        guard let frame = output.frame else { throw OffscreenRenderError.capture("Missing frame readback") }
        let input = tag.foreground.map { HeadlessInputOverlay.paint($0, over: frame, srgbBlend: tag.srgbBlend) } ?? frame
        let full = tag.lights.map {
            HeadlessRunner.paintTrafficLights(input, scale: outputs.args.pixelScale, lights: $0)
        } ?? input
        try outputs.deliver(full, clip: &clip, index: tag.index, time: tag.time, sample: tag.sample,
                            capture: output, lights: tag.lights)
        latest = (tag.index, full)
    }

    func pixels(at index: Int) -> Frame? {
        guard let (previous, frame) = latest, previous == index else { return nil }
        return frame
    }
}
