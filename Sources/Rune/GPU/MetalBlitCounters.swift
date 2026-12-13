#if canImport(Metal)
@preconcurrency import Metal
#if canImport(RuneStaging)
import RuneStaging
#endif

extension MTLCommandBuffer {
    func makeRuneBlitCommandEncoder() -> MTLBlitCommandEncoder? {
        #if canImport(RuneStaging)
        MetalEncoderCount.record(makeBlitCommandEncoder())
        #else
        makeBlitCommandEncoder()
        #endif
    }

    @available(macOS 11, iOS 14, tvOS 14, *)
    func makeRuneBlitCommandEncoder(descriptor: MTLBlitPassDescriptor) -> MTLBlitCommandEncoder? {
        #if canImport(RuneStaging)
        MetalEncoderCount.record(makeBlitCommandEncoder(descriptor: descriptor))
        #else
        makeBlitCommandEncoder(descriptor: descriptor)
        #endif
    }
}

public func metalDeviceBlitEncodersCreated(_ device: MTLDevice) -> UInt64 {
    #if canImport(RuneStaging)
    MetalEncoderCount.count(on: device)
    #else
    0
    #endif
}
#endif

public func metalBlitEncodersCreated() -> UInt64 {
    #if canImport(Metal) && canImport(RuneStaging)
    MetalEncoderCount.count()
    #else
    0
    #endif
}
