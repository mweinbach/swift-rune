#if canImport(Metal)
@preconcurrency import Metal

/// A layer's work textures follow it through target swaps. Each texture
/// keeps its own high-water size. A direct blur needs only one texture.
final class MetalLayerBlurScratch {
    private(set) var primary: MTLTexture?
    private(set) var secondary: MTLTexture?
    private(set) var uniformWrites: UInt64 = 0
    private(set) var allocations: UInt64 = 0
    private(set) var plan: LayerBlurWorkPlan?
    private var buffers: [Uniforms] = []
    private var active: Uniforms?

    // Metal constant buffer offsets must be aligned to 256 on Apple GPUs
    // when shared with a range of non-Apple devices.
    static let stride = (LayerBlurWorkPlan.uniformBytes + 255) & ~255

    private final class Reader {
        weak var command: MTLCommandBuffer?
        init(_ command: MTLCommandBuffer) { self.command = command }
    }

    private final class Uniforms {
        let buffer: MTLBuffer
        var key: LayerBlurWorkPlan.Key?
        var readers: [Reader] = []

        init?(device: MTLDevice) {
            guard let buffer = device.makeBuffer(
                length: 4 * MetalLayerBlurScratch.stride, options: .storageModeShared
            ) else { return nil }
            self.buffer = buffer
            buffer.label = "rune.layer.gaussian.uniforms"
        }

        func reap() {
            readers.removeAll { reader in
                guard let command = reader.command else { return true }
                return command.status == .completed || command.status == .error
            }
        }
    }

    func prepare(device: MTLDevice, command: MTLCommandBuffer, source: MTLTexture,
                 format: MTLPixelFormat, key: LayerBlurWorkPlan.Key) -> LayerBlurWorkPlan? {
        let prepared: LayerBlurWorkPlan
        if let plan, plan.key == key { prepared = plan }
        else { prepared = LayerBlurWorkPlan(key: key) }

        let cap = SIMD2(UInt32(source.width), UInt32(source.height))
        func ensure(_ texture: MTLTexture?, _ label: String) -> MTLTexture? {
            let have = texture.map { SIMD2(UInt32($0.width), UInt32($0.height)) }
            let need = LayerBlurConstants.workTargetSize(have: have, target: prepared.reduced, cap: cap)
            if let texture, have == need, texture.pixelFormat == format { return texture }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: Int(need.x), height: Int(need.y), mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            guard let made = device.makeTexture(descriptor: descriptor) else { return nil }
            made.label = label
            allocations &+= 1
            return made
        }

        guard let primary = ensure(primary, "rune.layer.gaussian.scratch") else { return nil }
        let work = prepared.passCount == 4 ? ensure(secondary, "rune.layer.gaussian.reduced") : nil
        guard prepared.passCount == 2 || work != nil else { return nil }
        self.primary = primary
        self.secondary = work
        plan = prepared
        prepareUniforms(device: device, command: command, plan: prepared)
        return prepared
    }

    /// A shared uniform can be read by overlapping frames. Never write it
    /// while any of those commands could still reference it. Keep at most
    /// three versions, with immediate constants as the pressure fallback.
    private func prepareUniforms(device: MTLDevice, command: MTLCommandBuffer,
                                 plan: LayerBlurWorkPlan) {
        for lane in buffers { lane.reap() }
        if let hit = buffers.first(where: { $0.key == plan.key }) {
            active = hit
        } else {
            let lane: Uniforms
            if let free = buffers.first(where: { $0.readers.isEmpty }) {
                lane = free
            } else {
                guard buffers.count < 3, let made = Uniforms(device: device) else {
                    active = nil
                    return
                }
                buffers.append(made)
                lane = made
            }
            let pointer = lane.buffer.contents()
            for pass in 0..<plan.passCount {
                let output = pointer.advanced(by: pass * Self.stride).bindMemory(
                    to: SIMD4<Float>.self, capacity: LayerBlurWorkPlan.uniformCount)
                plan.write(pass: pass, into: UnsafeMutableBufferPointer(
                    start: output, count: LayerBlurWorkPlan.uniformCount))
            }
            uniformWrites &+= UInt64(plan.passCount)
            lane.key = plan.key
            active = lane
        }
        if let active, active.readers.last?.command !== command {
            active.readers.append(Reader(command))
        }
    }

    func bind(_ encoder: MTLRenderCommandEncoder, pass: Int, plan: LayerBlurWorkPlan) {
        if let active {
            encoder.setFragmentBuffer(active.buffer, offset: pass * Self.stride, index: 0)
            return
        }
        withUnsafeTemporaryAllocation(of: SIMD4<Float>.self, capacity: LayerBlurWorkPlan.uniformCount) {
            plan.write(pass: pass, into: $0)
            encoder.setFragmentBytes($0.baseAddress!, length: LayerBlurWorkPlan.uniformBytes, index: 0)
        }
        uniformWrites &+= 1
    }

    func trim() {
        buffers.removeAll { lane in lane !== active }
    }

    func collect(into usage: inout GpuResourceUsage) {
        if let primary { usage.add(primary, to: .layerBlurScratch) }
        if let secondary { usage.add(secondary, to: .layerBlurScratch) }
        for lane in buffers { usage[.uniformBuffers].add(bytes: UInt64(lane.buffer.length)) }
    }

    var textureBytes: Int {
        func bytes(_ texture: MTLTexture?) -> Int {
            guard let texture else { return 0 }
            return texture.width * texture.height * LayerTextureSlot.bytesPerPixel(texture.pixelFormat)
        }
        return bytes(primary) + bytes(secondary)
    }
}
#endif
