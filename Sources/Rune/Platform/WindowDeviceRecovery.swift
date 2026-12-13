import Foundation

/// Keep one loss budget across successful replacements. Only a quiet
/// five-minute interval forgives an attempt in the current GPU mode.
struct WindowDeviceRecovery: Sendable {
    enum Step: Equatable {
        case ready
        case retry(at: Double)
        case giveUp(String)
    }

    private(set) var attempts = SurfaceRetries()
    private(set) var deadline: Double?
    private(set) var failure: String?

    mutating func step(at now: Double, policy: GpuFallbackPolicy, software: Bool, window: String? = nil,
                       reopening: Bool = false, replace: (GpuMode) throws -> Void) -> Step {
        if let failure { return .giveUp(failure) }
        if let deadline, now < deadline { return .retry(at: deadline) }
        // Closing a reusable window is not a loss. Count only a failed
        // reacquisition, keeping any existing loss history across closes.
        var reopenError: (any Error)?
        if reopening && deadline == nil {
            do {
                try replace(attempts.mode ?? .hardware)
                return .ready
            } catch {
                reopenError = error
            }
        }
        deadline = nil
        switch attempts.attempt(now: now, policy: policy, softwareAvailable: software) {
        case .giveUp:
            return exhaust("the window's GPU surface was lost \(GpuFallbackChain.lossLimit) times; giving up", window: window)
        case .replace(let mode, let switched):
            if switched {
                let minutes = Int(GpuFallbackChain.forgiveLossSeconds / 60)
                report(.degraded, .gpuSoftwareFallback, window,
                       "the GPU device was lost \(GpuFallbackChain.lossLimit) times within \(minutes) minutes; falling back to the software adapter")
            }
            do {
                if let reopenError { throw reopenError }
                try replace(mode)
                return .ready
            } catch {
                attempts.noteReplaceFailed(now: now)
                guard let retry = attempts.retry(now: now, policy: policy, softwareAvailable: software) else {
                    return exhaust("the window's GPU surface could not be replaced: \(error)", window: window)
                }
                deadline = retry
                report(.error, .gpuSurfaceReplaceRetry, window,
                       "could not replace the window's GPU surface, trying again: \(error)")
                return .retry(at: retry)
            }
        }
    }

    mutating func presented() { attempts.notePresented() }

    private func report(_ severity: DiagnosticSeverity, _ code: DiagnosticCode, _ window: String?, _ message: String) {
        FileHandle.standardError.write(Data("rune: \(message)\n".utf8))
        Diagnostic.emit(.gpu, severity, code, window: window, message: message)
    }

    private mutating func exhaust(_ message: String, window: String?) -> Step {
        failure = message
        report(.fatal, .gpuSurfaceGiveUp, window, message)
        return .giveUp(message)
    }
}

#if os(macOS)
import AppKit
import QuartzCore
import Metal

/// Attempted on an AppKit turn, outside the drawable lifetime. One retained
/// retry timer prevents coalesced wakes from running down the loss budget.
@MainActor
final class MetalWindowRecovery {
    private var recovery = WindowDeviceRecovery()
    private var scheduled = false
    private var releasedDevice: DeviceKey?

    var failed: Bool { recovery.failure != nil }

    func presented() { recovery.presented() }

    /// True if the host must skip this turn. A successful replacement
    /// proceeds to a full paint on its new command queue immediately.
    func suspend(_ renderer: MetalRenderer, window: NSWindow?, key: String?, release: () -> Void,
                 install: (MetalRenderer) -> Void,
                 retry: @escaping @MainActor @Sendable () -> Void, failed: (String) -> Void) -> Bool {
        guard renderer.gpuTracker.isLost else { return false }
        if recovery.failure != nil { return true }
        if releasedDevice != renderer.deviceKey {
            releasedDevice = renderer.deviceKey
            release()
        }
        return replace(key: key, create: {
            try MetalRenderer.makeWindowRenderer(device: MetalAdapterPicker.forScreen(window?.screen), preferred: true)
        }, install: install, retry: retry, failed: failed)
    }

    /// Reopening after a clean hide still honors a caller-owned device.
    /// A transient failure observes the same backoff as a lost drawable.
    func reopen(window: NSWindow?, key: String?, externalGpu: ExternalGpu?,
                install: (MetalRenderer) -> Void,
                retry: @escaping @MainActor @Sendable () -> Void, failed: (String) -> Void) -> Bool {
        replace(key: key, reopening: true, create: {
            try MetalRenderer.forWindow(externalGpu: externalGpu,
                                        preferredDevice: MetalAdapterPicker.forScreen(window?.screen))
        }, install: install, retry: retry, failed: failed)
    }

    private func replace(key: String?, reopening: Bool = false, create: () throws -> MetalRenderer,
                         install: (MetalRenderer) -> Void,
                         retry: @escaping @MainActor @Sendable () -> Void, failed: (String) -> Void) -> Bool {
        let now = CACurrentMediaTime()
        var fresh: MetalRenderer?
        let result = recovery.step(at: now, policy: GpuAdapterPicker.envPolicy(), software: false,
                                   window: key, reopening: reopening) { _ in
            fresh = try create()
        }
        switch result {
        case .ready:
            guard let fresh else { return true }
            install(fresh)
            return false
        case .retry(let deadline):
            if !scheduled {
                scheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now)) { [weak self] in
                    guard let self else { return }
                    self.scheduled = false
                    if self.recovery.deadline != nil { retry() }
                }
            }
            return true
        case .giveUp(let reason):
            failed(reason)
            return true
        }
    }
}
#endif
