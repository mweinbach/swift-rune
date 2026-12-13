import Foundation

public let MAX_DIAGNOSTIC_MESSAGE_BYTES = 512
public let MAX_DISTINCT_PER_CODE = 16

public enum DiagnosticSeverity: String, CaseIterable, Sendable, Codable {
    case degraded, error, fatal
}

public enum DiagnosticSubsystem: String, CaseIterable, Sendable, Codable {
    case gpu, surface, shader, overlay, image
}

public enum DiagnosticCode: String, CaseIterable, Sendable, Codable {
    case gpuBackendFeatureMissing = "gpu_backend_feature_missing"
    case gpuBackendUnavailable = "gpu_backend_unavailable"
    case gpuBackendOsUnsupported = "gpu_backend_os_unsupported"
    case gpuBackendFeatureFallback = "gpu_backend_feature_fallback"
    case gpuNoAdapter = "gpu_no_adapter"
    case gpuAdapterFallback = "gpu_adapter_fallback"
    case gpuDirectVulkanFallback = "gpu_direct_vulkan_fallback"
    case gpuDeviceLost = "gpu_device_lost"
    case gpuUncapturedError = "gpu_uncaptured_error"
    case gpuSoftwareFallback = "gpu_software_fallback"
    case gpuSurfaceReplaceRetry = "gpu_surface_replace_retry"
    case gpuSurfaceGiveUp = "gpu_surface_give_up"
    case surfaceConfigureFailed = "surface_configure_failed"
    case surfaceTransparencyUnavailable = "surface_transparency_unavailable"
    case surfaceFeatureFallback = "surface_feature_fallback"
    case surfaceCpuFallback = "surface_cpu_fallback"
    case surfaceUnavailable = "surface_unavailable"
    case surfaceSpinDetected = "surface_spin_detected"
    case surfaceMaterialFallback = "surface_material_fallback"
    case displayLinkWatchdogTripped = "display_link_watchdog_tripped"
    case shaderPipelineFallback = "shader_pipeline_fallback"
    case shaderElementFailed = "shader_element_failed"
    case shaderTextFallback = "shader_text_fallback"
    case shaderLayerInlineFallback = "shader_layer_inline_fallback"
    case shaderPrecompiledFallback = "shader_precompiled_fallback"
    case overlayUnavailable = "overlay_unavailable"
    case overlayFeatureFallback = "overlay_feature_fallback"
    case overlayPresentFailed = "overlay_present_failed"
    case overlayKeyboardWatchdogReleased = "overlay_keyboard_watchdog_released"
    case imageDecodePanic = "image_decode_panic"
    case imageWorkerUnavailable = "image_worker_unavailable"
    case imagePixelUpdateDropped = "image_pixel_update_dropped"
    case imageCursorRejected = "image_cursor_rejected"
    case imageFontLoadFailed = "image_font_load_failed"
    case diagnosticsMuted = "diagnostics_muted"

    /// Codes for general diagnostic notices have no owning subsystem.
    public var subsystem: DiagnosticSubsystem? {
        switch self {
        case .gpuBackendFeatureMissing, .gpuBackendUnavailable, .gpuBackendOsUnsupported,
             .gpuBackendFeatureFallback, .gpuNoAdapter, .gpuAdapterFallback, .gpuDirectVulkanFallback,
             .gpuDeviceLost, .gpuUncapturedError, .gpuSoftwareFallback, .gpuSurfaceReplaceRetry,
             .gpuSurfaceGiveUp:
            return .gpu
        case .surfaceConfigureFailed, .surfaceTransparencyUnavailable, .surfaceFeatureFallback,
             .surfaceCpuFallback, .surfaceUnavailable, .surfaceSpinDetected, .surfaceMaterialFallback,
             .displayLinkWatchdogTripped:
            return .surface
        case .shaderPipelineFallback, .shaderElementFailed, .shaderTextFallback, .shaderLayerInlineFallback,
             .shaderPrecompiledFallback:
            return .shader
        case .overlayUnavailable, .overlayFeatureFallback, .overlayPresentFailed,
             .overlayKeyboardWatchdogReleased:
            return .overlay
        case .imageDecodePanic, .imageWorkerUnavailable, .imagePixelUpdateDropped, .imageCursorRejected,
             .imageFontLoadFailed:
            return .image
        case .diagnosticsMuted:
            return nil
        }
    }
}

extension DiagnosticCode: CustomStringConvertible {
    public var description: String { rawValue }
}

extension DiagnosticSeverity: CustomStringConvertible {
    public var description: String { rawValue }
}

extension DiagnosticSubsystem: CustomStringConvertible {
    public var description: String { rawValue }
}

/// A structured, bounded driver or runtime message. The time is monotonic
/// process uptime in seconds, so it can be correlated with frame timings.
public struct Diagnostic: Sendable, Equatable {
    public let subsystem: DiagnosticSubsystem
    public let severity: DiagnosticSeverity
    public let code: DiagnosticCode
    public let message: String
    public let window: String?
    public let at: Double

    public typealias Hook = @Sendable (Diagnostic) throws -> Void

    public static var hasListeners: Bool { DiagnosticRegistry.shared.hasListeners }

    /// Zero while there are no listeners. A new listener or a deduplication
    /// reset advances the generation so hot paths can report again.
    public static var listenerEpoch: UInt64 { DiagnosticRegistry.shared.listenerEpoch }

    private static func normalizedWindow(_ window: String?) -> String? {
        guard let window else { return nil }
        let label = truncateMessage(window, fallback: "")
        return label.isEmpty ? nil : label
    }

    /// Allow a recovered window to report failures again while preserving
    /// sibling windows' deduplication. Device loss resets for every window.
    public static func resetCodeForWindow(_ code: DiagnosticCode, window: String?) {
        guard hasListeners else { return }
        DiagnosticRegistry.shared.reset(code, window: normalizedWindow(window).map { Data($0.utf8) })
    }

    public static func truncateMessage(_ message: String, fallback: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = trimmed.isEmpty ? fallback.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        let bytes = text.utf8
        guard bytes.count > MAX_DIAGNOSTIC_MESSAGE_BYTES else { return text }
        var end = bytes.index(bytes.startIndex, offsetBy: MAX_DIAGNOSTIC_MESSAGE_BYTES - 3)
        while bytes[end] & 0xc0 == 0x80 { bytes.formIndex(before: &end) }
        return String(decoding: bytes[..<end], as: UTF8.self) + "..."
    }

    /// Recovery lets listeners see the next failure again.
    public static func resetCode(_ code: DiagnosticCode) {
        DiagnosticRegistry.shared.reset(code)
    }

    public static func emit(_ subsystem: DiagnosticSubsystem, _ severity: DiagnosticSeverity,
                            _ code: DiagnosticCode, window: String? = nil,
                            message: @autoclosure () -> String) {
        guard hasListeners else { return }
        let thread = Thread.current.threadDictionary
        let key = "rune.diagnostic.dispatch"
        guard thread[key] == nil else { return }
        let value = Diagnostic(subsystem: subsystem, severity: severity, code: code,
                               message: truncateMessage(message(), fallback: code.rawValue),
                               window: normalizedWindow(window), at: ProcessInfo.processInfo.systemUptime)
        let deliveries = DiagnosticRegistry.shared.plan(value)
        guard !deliveries.isEmpty else { return }
        thread[key] = true
        defer { thread.removeObject(forKey: key) }
        for (hook, item) in deliveries { try? hook(item) }
    }
}

private struct DiagnosticBucket {
    struct Key: Hashable {
        let window: Data?
        let message: Data
    }

    private var seen: Set<Key> = []
    private var delivered = 0
    private var silenced = false

    mutating func forget(window: Data?) {
        let previous = seen.count
        seen = seen.filter { $0.window != window }
        if seen.count < previous {
            delivered = seen.count
            silenced = false
        }
    }

    mutating func accept(_ value: Diagnostic) -> Diagnostic? {
        guard !silenced else { return nil }
        let discrete = value.code == .gpuDeviceLost || value.code == .displayLinkWatchdogTripped
        if !discrete {
            let key = Key(window: value.window.map { Data($0.utf8) }, message: Data(value.message.utf8))
            guard !seen.contains(key) else { return nil }
            if delivered < MAX_DISTINCT_PER_CODE { seen.insert(key) }
        }
        guard delivered == MAX_DISTINCT_PER_CODE else {
            delivered += 1
            return value
        }
        silenced = true
        let distinct = discrete ? "" : " distinct"
        let text = "\(MAX_DISTINCT_PER_CODE)\(distinct) `\(value.code.rawValue)` diagnostics emitted; further diagnostics for this code are muted"
        return Diagnostic(subsystem: value.subsystem, severity: .degraded, code: .diagnosticsMuted,
                          message: text, window: nil, at: value.at)
    }
}

private final class DiagnosticSink {
    let hook: Diagnostic.Hook
    var buckets: [DiagnosticCode: DiagnosticBucket] = [:]

    init(_ hook: @escaping Diagnostic.Hook) { self.hook = hook }

    func accept(_ value: Diagnostic) -> (Diagnostic.Hook, Diagnostic)? {
        guard let item = buckets[value.code, default: DiagnosticBucket()].accept(value) else { return nil }
        return (hook, item)
    }
}

/// Each subscriber has a separate budget. Delivery and callback destruction
/// both run after unlocking, allowing listeners to replace themselves.
private final class DiagnosticRegistry: @unchecked Sendable {
    static let shared = DiagnosticRegistry()
    private let lock = NSLock()
    private var primary: DiagnosticSink?
    private var taps: [DiagnosticSink] = []
    private var epoch: UInt64 = 0

    var listenerEpoch: UInt64 {
        lock.withLock { primary == nil && taps.isEmpty ? 0 : epoch }
    }

    private func advanceEpoch() {
        epoch &+= 1
        if epoch == 0 { epoch = 1 }
    }

    var hasListeners: Bool { lock.withLock { primary != nil || !taps.isEmpty } }

    func replace(_ sink: DiagnosticSink?) {
        let previous = lock.withLock {
            let old = primary
            primary = sink
            if sink != nil { advanceEpoch() }
            return old
        }
        withExtendedLifetime(previous) {}
    }

    func add(_ sink: DiagnosticSink) {
        lock.withLock {
            taps.append(sink)
            advanceEpoch()
        }
    }

    func remove(_ id: ObjectIdentifier) {
        let previous = lock.withLock { () -> DiagnosticSink? in
            guard let index = taps.firstIndex(where: { ObjectIdentifier($0) == id }) else { return nil }
            return taps.remove(at: index)
        }
        withExtendedLifetime(previous) {}
    }

    func reset(_ code: DiagnosticCode) {
        lock.withLock {
            guard primary != nil || !taps.isEmpty else { return }
            primary?.buckets[code] = nil
            for tap in taps { tap.buckets[code] = nil }
            advanceEpoch()
        }
    }

    func reset(_ code: DiagnosticCode, window: Data?) {
        guard code != .gpuDeviceLost && code != .displayLinkWatchdogTripped else { return reset(code) }
        lock.withLock {
            guard primary != nil || !taps.isEmpty else { return }
            primary?.buckets[code]?.forget(window: window)
            for tap in taps { tap.buckets[code]?.forget(window: window) }
            advanceEpoch()
        }
    }

    func plan(_ value: Diagnostic) -> [(Diagnostic.Hook, Diagnostic)] {
        lock.withLock {
            var deliveries: [(Diagnostic.Hook, Diagnostic)] = []
            if let first = primary?.accept(value) { deliveries.append(first) }
            for sink in taps {
                if let next = sink.accept(value) { deliveries.append(next) }
            }
            return deliveries
        }
    }
}

/// Retain this token for the desired lifetime of a scoped observer.
public final class DiagnosticGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var id: ObjectIdentifier?

    fileprivate init(_ sink: DiagnosticSink) { id = ObjectIdentifier(sink) }

    public func cancel() {
        let old = lock.withLock {
            defer { id = nil }
            return id
        }
        if let old { DiagnosticRegistry.shared.remove(old) }
    }

    deinit { cancel() }
}

/// Installs the process-wide diagnostic callback. Scoped taps are independent.
public func onDiagnostic(_ hook: @escaping Diagnostic.Hook) {
    DiagnosticRegistry.shared.replace(DiagnosticSink(hook))
}

public func clearDiagnosticHook() {
    DiagnosticRegistry.shared.replace(nil)
}

public func tapDiagnostics(_ hook: @escaping Diagnostic.Hook) -> DiagnosticGuard {
    let sink = DiagnosticSink(hook)
    DiagnosticRegistry.shared.add(sink)
    return DiagnosticGuard(sink)
}
