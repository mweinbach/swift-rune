extension LayerPoolLimits {
    public static let warmSpareTargets = 4
    public static let spareTrimGraceFrames: UInt64 = 120
    public static let retainedTrimGraceFrames: UInt64 = 4
    public static let activeTrimReleaseFrames: UInt64 = 16

    public static func warmSpareBytes(bytesPerPixel: Int) -> Int {
        let (bytes, overflow) = max(0, bytesPerPixel).multipliedReportingOverflow(by: 256 * 1024)
        return overflow ? .max : bytes
    }
}

#if canImport(Metal)
import Metal
import Foundation

extension MetalRenderer {
    @discardableResult
    public func trimSpareToWarm() -> Bool { renderEngine.layersPool.trimSpareToWarm() }

    @discardableResult
    public func onWindowFocus(_ focused: Bool, at now: ContinuousClock.Instant = .now) -> Bool {
        let engine = renderEngine
        engine.damageLock.withLock {
            let admission = engine.damage.admission
            engine.damage.policy.step(.windowFocus(focused), policy: admission, now: now)
        }
        return !focused && trimUnfocusedResources(at: now)
    }

    public func isDamageSustainedUnfocused(at now: ContinuousClock.Instant = .now) -> Bool {
        renderEngine.damageLock.withLock { renderEngine.damage.policy.sustainedUnfocus(at: now) }
    }

    @discardableResult
    public func trimUnfocusedResources(at now: @autoclosure () -> ContinuousClock.Instant = .now) -> Bool {
        let engine = renderEngine
        var eligible = false
        let retired: RenderFrameEngine.RetainedDamageTarget? = engine.damageLock.withLock {
            guard engine.damage.policy.sustainedUnfocus(at: now()), engine.damage.armed.isEmpty else { return nil }
            eligible = true
            guard let target = engine.damage.retained else { return nil }
            engine.damage.clearRetained()
            return target
        }
        guard eligible else { return false }
        if retired != nil { engine.loopPixelCheck?.release() }
        return engine.layersPool.trimSpareToWarm(all: true) || retired != nil
    }

    /// Trimming occurs between submissions. Do not wait on the command queue,
    /// discard an armed damage pass or invalidate a live retained layer.
    func trimUnused() {
        trimUnusedSurfaces()
        if !hasActiveEffectWarmWorker && !asyncPipelinesPending {
            ShaderLibraryCache.trimModules(on: device)
        }
        trimUnfocusedResources()
        let engine = renderEngine
        let bpp = engine.currentFormat == .rgba16Float ? 8 : 4
        engine.layersPool.trimUnused(bytesPerPixel: bpp)
        if !engine.gpuLoss.isLostOrTerminalFailed,
           engine.uploader.demoteQuietUploads(at: ProcessInfo.processInfo.systemUptime) {
            disarmPose()
            engine.invalidateDamage()
        }
        engine.trimInactiveBackdrops()
        trimDamageUnused()
        trimDamageActive()
    }
}
#endif

extension OffscreenGPURenderer {
    /// Reduce idle layer storage to the warm reuse budget between submissions.
    @discardableResult
    public func trimSpareToWarm() -> Bool {
        #if canImport(Metal)
        return metal.trimSpareToWarm()
        #elseif canImport(CRuneOffscreenGL)
        guard (try? context.makeCurrent()) != nil else { return false }
        return gl.trimSpareToWarm()
        #else
        return false
        #endif
    }

    /// Forward host focus transitions to the renderer. A short interruption
    /// preserves the retained target and its damage history.
    @discardableResult
    public func onWindowFocus(_ focused: Bool, at now: ContinuousClock.Instant = .now) -> Bool {
        #if canImport(Metal)
        return metal.onWindowFocus(focused, at: now)
        #elseif canImport(CRuneOffscreenGL)
        guard (try? context.makeCurrent()) != nil else { return false }
        return gl.onWindowFocus(focused, at: now)
        #else
        return false
        #endif
    }

    public func isDamageSustainedUnfocused(at now: ContinuousClock.Instant = .now) -> Bool {
        #if canImport(Metal)
        return metal.isDamageSustainedUnfocused(at: now)
        #elseif canImport(CRuneOffscreenGL)
        return gl.isDamageSustainedUnfocused(at: now)
        #else
        return false
        #endif
    }

    /// Drop optional retained resources after two seconds out of focus.
    /// Returns true only when storage was actually released.
    @discardableResult
    public func trimUnfocusedResources(at now: ContinuousClock.Instant = .now) -> Bool {
        #if canImport(Metal)
        return metal.trimUnfocusedResources(at: now)
        #elseif canImport(CRuneOffscreenGL)
        guard (try? context.makeCurrent()) != nil else { return false }
        return gl.trimUnfocusedResources(at: now)
        #else
        return false
        #endif
    }
}
