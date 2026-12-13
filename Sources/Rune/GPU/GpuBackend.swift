import Foundation

/// GPU backend selection (`rune::GpuBackend`).
public enum GpuBackend: String, Sendable, Equatable, Hashable, Codable {
    case auto
    case metal
    case vulkan
    case dx12
    case gl
    case webGpu
    case software
}

public extension GpuBackendPolicy {
    /// WebGPU adapter probes are distinct from Swift's host-native backend.
    /// Windows uses DX12. Linux can probe GL lazily after a Vulkan miss.
    static func defaultWgpuBackends(windows: Bool) -> Set<GpuBackend> {
        windows ? [.dx12] : [.metal, .vulkan, .dx12, .gl, .webGpu]
    }

    static func wgpuBackendsOverride(for env: String?) -> Set<GpuBackend>? {
        switch env?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "gl", "gles": return [.gl]
        default: return nil
        }
    }

    static func activeWgpuBackends(windows: Bool, linux: Bool, glesEnabled: Bool,
                                   env: String?) -> Set<GpuBackend> {
        if glesEnabled, let override = wgpuBackendsOverride(for: env) { return override }
        return linux ? [.vulkan] : defaultWgpuBackends(windows: windows)
    }

    static func linuxLazyGlEnabled(linux: Bool, env: String?) -> Bool {
        linux && wgpuBackendsOverride(for: env) == nil
    }

    static var androidSurfaceBackends: [GpuBackend] { [.vulkan, .gl] }

    static func singleBackendMatches(_ adapter: GpuBackend, expected: Set<GpuBackend>) -> Bool {
        expected.count == 1 && expected.contains(adapter)
    }

    static func nonAppleReason(glesEnabled: Bool, env: String?) -> String {
        guard glesEnabled else { return "" }
        switch env?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "gl": return "RUNE_GPU_BACKEND=gl"
        case "gles": return "RUNE_GPU_BACKEND=gles"
        default: return ""
        }
    }
}

extension GpuBackendPolicy {
    @inline(never) private static func degraded(_ code: DiagnosticCode, _ message: String) {
        Diagnostic.emit(.gpu, .degraded, code, message: message)
        FileHandle.standardError.write(Data("rune: \(message)\n".utf8))
    }

    @inline(never) static func reportMetalFeatureMissing() {
        degraded(.gpuBackendFeatureMissing, "GpuBackend.metal needs Rune's metal-backend support")
    }

    @inline(never) static func reportMetalUnavailable(_ reason: String) {
        degraded(.gpuBackendUnavailable, "Rune's Metal backend could not initialize (\(reason))")
    }

    @inline(never) static func reportMetalOSUnsupported() {
        degraded(.gpuBackendOsUnsupported, "Rune's Metal backend needs macOS \(macosFloor) or iOS \(iosFloor)")
    }

    @inline(never) static func reportMetalFeatureFallback(_ missing: String) {
        degraded(.gpuBackendFeatureFallback, "the compositor wants \(missing), which Rune's Metal backend lacks")
    }
}
