#if canImport(Metal) && canImport(QuartzCore)
import Foundation
@preconcurrency import Metal

extension MetalRenderer {
    /// Select a second adapter only for an automatic window or headless
    /// request. External queues, caller-owned layers and explicit device
    /// initializers never pass through adapter replacement.
    static func makeOnAvailableAdapter(
        preferredDevice: MTLDevice? = nil, warmed: WarmedGpuHandle? = nil, presented: Bool
    ) throws -> MetalRenderer {
        guard let first = warmed?.device ?? preferredDevice
                ?? (try? MetalAdapterPicker.pick(presented: presented).get().device)
        else { throw RendererError.metalUnavailable }

        var firstError: (SurfaceSetupError, any Error)?
        var lastError: (SurfaceSetupError, any Error)?
        func failure(_ error: any Error, kind: GpuFallbackFailure) -> SurfaceSetupError {
            let setup = classifySetupError(error, defaultKind: kind)
            if firstError == nil { firstError = (setup, error) }
            lastError = (setup, error)
            return setup
        }

        do {
            return try SurfaceSetupPolicy.trySetup(
                instance: (), policy: GpuAdapterPicker.envPolicy(), presented: presented,
                makeSurface: { _ in () },
                pick: { _, _ in first },
                enumerate: { _ -> [MTLDevice] in
                    #if os(macOS)
                    MTLCopyAllDevices()
                    #else
                    []
                    #endif
                },
                describe: { device, _, index in
                    #if os(macOS)
                    let type: GpuDeviceType = device.isLowPower ? .integratedGpu : .discreteGpu
                    let supported = !presented || !device.isHeadless
                    #else
                    let type = GpuDeviceType.integratedGpu
                    let supported = true
                    #endif
                    // These two words form an opaque local identity. Metal
                    // registry IDs distinguish equal-named external GPUs.
                    return GpuFallbackCandidate(
                        index: index, name: device.name, deviceType: type,
                        vendor: UInt32(truncatingIfNeeded: device.registryID >> 32),
                        device: UInt32(truncatingIfNeeded: device.registryID),
                        surfaceSupported: supported)
                },
                create: { device -> WarmedGpuHandle in
                    if let warmed, warmed.device.registryID == device.registryID { return warmed }
                    guard let queue = device.makeCommandQueue() else {
                        throw failure(RendererError.metalUnavailable, kind: .deviceCreate)
                    }
                    return WarmedGpuHandle(device: device, commandQueue: queue, tracker: GpuDeviceTracker(device: device))
                },
                setup: { handle, _ in
                    guard handle.isAlive else { throw SurfaceSetupError.deviceLost("Metal device was lost during setup") }
                    #if os(macOS)
                    if presented && handle.device.isHeadless {
                        throw SurfaceSetupError.unsupported("\(handle.device.name) cannot display a window")
                    }
                    #endif
                    do {
                        return try handle.lease.errorScopes.checkedSync { try MetalRenderer(warmed: handle) }
                    } catch {
                        throw failure(error, kind: .shaderRejected)
                    }
                })
        } catch {
            // Keep throwing the driver's original error to Swift callers.
            if let (classified, original) = firstError, classified == error { throw original }
            if let (classified, original) = lastError, classified == error { throw original }
            throw error
        }
    }

    private static func classifySetupError(_ error: any Error, defaultKind: GpuFallbackFailure) -> SurfaceSetupError {
        if let failure = error as? RendererError {
            let kind: GpuFallbackFailure = switch failure {
            case .metalUnavailable: .deviceCreate
            case .shaderCompileFailed: .shaderRejected
            case .textureAllocationFailed: .outOfMemory
            case .missingCachedLayer: .surfaceRefused
            }
            return SurfaceSetupError(kind: kind, message: failure.description)
        }
        let native = error as NSError
        if native.domain == MTLCommandBufferErrorDomain {
            let code = MTLCommandBufferError.Code(rawValue: UInt(bitPattern: native.code))
            return SurfaceSetupError(kind: code == .outOfMemory ? .outOfMemory : .deviceLost,
                                     message: native.localizedDescription)
        }
        return SurfaceSetupError.classify(error, defaultKind: defaultKind)
    }
}
#endif
