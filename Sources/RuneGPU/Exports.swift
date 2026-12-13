// Keep type identity across the standalone import and existing Rune clients.
@_exported import Rune
import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

public let ALLOW_NO_GPU_ENV = GpuAdapterPicker.allowNoGpuEnvironment

public func allowNoGpuTests() -> Bool {
    GpuAdapterPicker.allowNoGpuTests()
}

public func isMissingAdapterError(_ error: String) -> Bool {
    GpuAdapterPicker.isMissingAdapterError(error)
}

public func skipTestWithoutGpu(_ error: String) throws -> Bool {
    try GpuAdapterPicker.skipTestWithoutGpu(error)
}

public func skipTestWithoutGpuWith(_ allow: Bool, error: String) throws -> Bool {
    try GpuAdapterPicker.skipTestWithoutGpu(error, allow: allow)
}

/// Borrow the actual renderer from a live handle. GL calls stay inside the
/// owning context's callback and no device or context is retained.
public func describeGpu(_ handle: GpuHandle) -> String? {
    #if canImport(Metal)
    return handle.with { device, _ in
        GpuBackendPolicy.describe(deviceName: device.name, native: true,
                                  env: ProcessInfo.processInfo.environment["RUNE_GPU_BACKEND"])
    }
    #elseif canImport(CRuneGL)
    return handle.withOpenGL { resolve -> String? in
        typealias GetString = @convention(c) (UInt32) -> UnsafePointer<UInt8>?
        guard let address = resolve("glGetString"),
              let name = unsafeBitCast(address, to: GetString.self)(0x1F01) else { return nil }
        return GpuBackendPolicy.describe(deviceName: String(cString: name), native: false,
                                         env: ProcessInfo.processInfo.environment["RUNE_GPU_BACKEND"])
    } ?? nil
    #else
    return nil
    #endif
}
