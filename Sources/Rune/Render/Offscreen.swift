// crates/rune-render/src/offscreen.rs and crates/rune/src/render/offscreen.rs

/// An offscreen color attachment. Creating an owned target also allocates a
/// readback slot. Wrapping a texture leaves pixels on the GPU until the caller
/// opts in to readback, so render-only textures do not need copy-source access.
public final class Offscreen {
    public let texture: GpuFrameTexture
    public var view: GpuFrameTexture { texture }
    public var width: Int { texture.width }
    public var height: Int { texture.height }
    public var format: GpuTextureFormat { texture.format }
    public var hasReadback: Bool { staging != nil }

    private var staging: GpuReadbackSlot?
    private var pending: GpuFrameCommands?
    private var lastRead: [UInt8]?

    public convenience init(device: GpuFrameDevice, width: Int, height: Int,
                            format: GpuTextureFormat = OFFSCREEN_FORMAT) throws {
        try self.init(texture: device.makeTexture(width: width, height: height, format: format,
                                                usage: [.renderAttachment, .copySrc]))
        try withReadback()
    }

    /// GpuFrameTexture enforces the single-sample 2D texture contract on import.
    public init(texture: GpuFrameTexture) throws {
        guard texture.width > 0, texture.height > 0, texture.usage.contains(.renderAttachment) else {
            throw OffscreenRenderError.capture("Offscreen requires a nonempty render attachment")
        }
        self.texture = texture
    }

    public static func fromTexture(_ texture: GpuFrameTexture) throws -> Offscreen {
        try Offscreen(texture: texture)
    }

    private func validateDevice(_ device: GpuFrameDevice?) throws {
        if let device, device !== texture.device {
            throw OffscreenRenderError.capture("Offscreen texture belongs to a different GPU frame device")
        }
    }

    @discardableResult
    public func withReadback(_ device: GpuFrameDevice? = nil) throws -> Offscreen {
        try validateDevice(device)
        guard texture.usage.contains(.copySrc) else {
            throw OffscreenRenderError.capture("Offscreen readback requires copy-source access")
        }
        if staging == nil { staging = try GpuReadbackSlot(texture) }
        return self
    }

    /// Encode a readback of the current image, before any further work the
    /// caller adds to the command buffer. A render-only target skips the copy.
    public func copy(_ commands: GpuFrameCommands) throws {
        guard let staging else { return }
        try validateDevice(commands.device)
        guard !commands.committed else {
            throw OffscreenRenderError.capture("Cannot copy to an already submitted command buffer")
        }
        // A preceding, unread PBO may still be in flight. Leave its storage to
        // the driver and publish the replacement only after encoding succeeds.
        let slot = try pending == nil ? staging : GpuReadbackSlot(texture)
        try slot.copy(commands, source: texture)
        self.staging = slot
        pending = commands
        lastRead = nil
    }

    /// Wait for the most recent copy. Rows are tightly packed, top to bottom,
    /// preserving BGRA, packed RGB10A2 and half-float channels in native format.
    public func read(_ device: GpuFrameDevice? = nil) throws -> [UInt8] {
        try validateDevice(device)
        guard let staging else {
            throw OffscreenRenderError.capture("Offscreen has no readback buffer. Call withReadback() first")
        }
        if let lastRead { return lastRead }
        guard let pending else { throw OffscreenRenderError.capture("Offscreen has no encoded copy") }
        try pending.complete(wait: true)
        let bytes = try staging.take()
        self.pending = nil
        lastRead = bytes
        return bytes
    }

    public func intoTexture() -> GpuFrameTexture { texture }
}

/// Completion of a submitted offscreen draw. Rendering stays asynchronous
/// unless a frame capture is waiting for pixels or the caller explicitly waits.
public struct OffscreenSubmission {
    let commands: GpuFrameCommands

    @discardableResult
    public func complete(wait: Bool = true) throws -> Bool {
        try commands.complete(wait: wait)
    }
}

extension OffscreenGPURenderer {
    /// Keep the capture queue outstanding while building the frame. Otherwise
    /// the headless fallback would answer it before any GPU effects are drawn.
    func withOffscreenRuntimeFrame<State, Result>(
        _ runtime: Runtime<State>, at time: Double, encode: (RenderFrame) throws -> Result
    ) throws -> Result {
        let hosted = CaptureRegistry.withHost(runtime.runtimeId, create: false) { $0.hosted } ?? false
        if !hosted { runtime.setCaptureHosted(true) }
        defer { if !hosted { runtime.setCaptureHosted(false) } }
        do {
            let result = try encode(frame(runtime, at: time))
            runtime.submittedWithoutClock()
            return result
        } catch {
            runtime.failPendingFrameCaptures(.failed(String(describing: error)))
            throw error
        }
    }

    /// Draw into a caller-owned GPU target. The hook runs after all requested
    /// copies have been encoded and before this submission is committed.
    @discardableResult
    public func renderRuntimeToOffscreen<State>(
        _ runtime: Runtime<State>, target: Offscreen, at time: Double = 0,
        beforeSubmit: (GpuFrameCommands) -> Void = { _ in }
    ) throws -> OffscreenSubmission {
        guard target.texture.device.renderer === self else {
            throw OffscreenRenderError.capture("Offscreen texture belongs to a different GPU renderer")
        }
        return try withOffscreenRuntimeFrame(runtime, at: time) { built in
            let commands = try GpuFrameCommands(target.texture)
            _ = try commands.render(built, into: target.texture, compositor: nil, runtime: runtime,
                                    at: time, dt: 0, updateMs: 0)
            try target.copy(commands)
            commands.captureFrame(runtime, from: target.texture, srgbBlend: built.srgbBlend)
            try commands.withSubmissionAccess { beforeSubmit(commands) }
            try commands.commit()
            return OffscreenSubmission(commands: commands)
        }
    }
}
