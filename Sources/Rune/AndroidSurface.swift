import Foundation

// MARK: - Android Shared Swapchain & Acquisition Guard (platform/android/surface.rs)

/// Error returned when an Android surface refuses configuration or resize.
public struct AndroidSurfaceError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Single swapchain acquisition outcome translated from the underlying GPU surface
/// (`platform::android::surface::AcquireOutcome`).
public enum AndroidSurfaceAcquireOutcome<T> {
    case ready(T)
    case outdatedOrLost
    case other
}

/// Reason a drawable frame acquisition missed (`window::Missed`).
public enum AndroidSurfaceMissed: Equatable, Sendable {
    case occluded
    case outdated
    case unconfigured
    case timeout
}

/// Result of a guarded swapchain acquisition (`frame::host_step::Acquire`).
public enum AndroidSurfaceAcquire<T> {
    case ready(T)
    case missed(AndroidSurfaceMissed)
}

extension AndroidSurfaceAcquire: Equatable where T: Equatable {}
extension AndroidSurfaceAcquire: Sendable where T: Sendable {}

/// Embedded surface lifecycle event fed to `AndroidEmbedSurfaceHealth` (`platform::embed_frame::EmbedSurfaceEvent`).
public enum AndroidEmbedSurfaceEvent: Equatable, Sendable {
    case presented
    case missed(AndroidSurfaceMissed)
    case resized
}

/// Health of an embedded Android swapchain's drawable acquisition across frames
/// (`platform::embed_frame::EmbedSurfaceHealth`).
public enum AndroidEmbedSurfaceHealth: Equatable, Sendable {
    /// Consecutive outdated or timed-out drawable frames retried before stopping display-link ticks
    /// until a resize or a drawn frame clears the run.
    public static let maxLostRetries: UInt8 = 5

    case ready
    case retrying(failures: UInt8)
    case gaveUp

    /// Steps the embedded surface state and returns whether the missed frame should ask
    /// Choreographer to keep ticking immediately.
    @discardableResult
    public mutating func step(_ event: AndroidEmbedSurfaceEvent) -> Bool {
        switch (self, event) {
        case (_, .presented), (_, .resized):
            self = .ready
            return false
        case (.ready, .missed(.outdated)), (.ready, .missed(.timeout)):
            self = .retrying(failures: 1)
            return true
        case (.retrying(let failures), .missed(.outdated)), (.retrying(let failures), .missed(.timeout)):
            let next = failures == .max ? failures : failures + 1
            if next >= Self.maxLostRetries {
                self = .gaveUp
                return false
            } else {
                self = .retrying(failures: next)
                return true
            }
        case (_, .missed(.unconfigured)):
            self = .gaveUp
            return false
        case (_, .missed):
            return false
        }
    }
}

/// Swapchain composite alpha modes mirrored from `wgpu::CompositeAlphaMode` (`platform/android/surface.rs`, #3036).
public enum AndroidSurfaceCompositeAlphaMode: Equatable, Sendable {
    case auto
    case opaque
    case preMultiplied
    case postMultiplied
    case inherit
}

/// GPU backend for Android surface alpha selection (`platform/android/surface.rs`, #3036).
public enum AndroidSurfaceBackend: Equatable, Sendable {
    case vulkan
    case gles
}

/// The swapchain composite alpha mode and resulting runtime transparency for an Android surface
/// (`platform::android::surface::SurfaceAlpha`, #3036).
public struct AndroidSurfaceAlpha: Equatable, Sendable {
    public var mode: AndroidSurfaceCompositeAlphaMode
    public var transparent: Bool

    public init(mode: AndroidSurfaceCompositeAlphaMode, transparent: Bool) {
        self.mode = mode
        self.transparent = transparent
    }
}

/// Portable representation of the attached Android swapchain configuration.
public struct AndroidSurfaceConfiguration: Equatable, Sendable {
    public var width: UInt32
    public var height: UInt32
    public var srgbBlend: Bool
    public var alphaMode: AndroidSurfaceCompositeAlphaMode
    public var maxTextureDimension2D: UInt32

    public init(
        width: UInt32,
        height: UInt32,
        srgbBlend: Bool = true,
        alphaMode: AndroidSurfaceCompositeAlphaMode = .auto,
        maxTextureDimension2D: UInt32 = 8192
    ) {
        self.width = width
        self.height = height
        self.srgbBlend = srgbBlend
        self.alphaMode = alphaMode
        self.maxTextureDimension2D = max(1, maxTextureDimension2D)
    }
}

/// Pure swapchain acquisition and resize guards (`platform/android/surface.rs`).
public enum AndroidSurfaceGuard {
    static func canSkipUnchangedBeforeAcquire(surfacePresented: Bool, hasCompositor: Bool, gpuLost: Bool) -> Bool {
        surfacePresented && !hasCompositor && !gpuLost
    }

    static func reportFailure(_ message: String) {
        Diagnostic.emit(.surface, .error, .surfaceConfigureFailed, message: message)
        #if os(Android)
        AndroidLogcat.write(priority: .error, text: message)
        #endif
    }

    static func reportUnavailableTransparency() {
        let message = "android surface transparency is unavailable on this GPU adapter; using an opaque surface"
        Diagnostic.emit(.surface, .degraded, .surfaceTransparencyUnavailable, message: message)
        #if os(Android)
        AndroidLogcat.write(priority: .warn, text: message)
        #endif
    }

    static func pixelExtent(_ dimension: Float, scale: Float, maximum: UInt32) -> UInt32 {
        let pixels = (dimension * scale).rounded()
        guard pixels > 1 else { return 1 }
        return min(UInt32(exactly: pixels) ?? .max, maximum)
    }

    /// Guards swapchain acquisition against a lost GPU device and missing surface, retrying once
    /// through `reconfigure` on `outdatedOrLost` only while the GPU remains healthy.
    public static func acquireGuarded<T>(
        gpuLost: () -> Bool,
        hasSurface: Bool,
        getTexture: () -> AndroidSurfaceAcquireOutcome<T>,
        reconfigure: () -> Result<Void, AndroidSurfaceError>
    ) -> AndroidSurfaceAcquire<T> {
        if gpuLost() || !hasSurface {
            return .missed(.unconfigured)
        }
        var retries: UInt8 = 1
        while true {
            switch getTexture() {
            case .ready(let frame):
                return .ready(frame)
            case .outdatedOrLost:
                if gpuLost() {
                    return .missed(.unconfigured)
                }
                if case .failure(let error) = reconfigure() {
                    reportFailure("android surface refused reconfiguration: \(error)")
                    return .missed(.unconfigured)
                }
                if retries == 0 {
                    return .missed(.outdated)
                }
                retries -= 1
            case .other:
                return .missed(.timeout)
            }
        }
    }

    /// Configures a candidate surface size before committing it into `config`, so a rejected resize
    /// preserves the last valid dimensions and does not reset `surfaceHealth` from `.gaveUp` back
    /// to `.ready`.
    public static func applyResizeConfig(
        _ config: inout AndroidSurfaceConfiguration,
        surfaceHealth: inout AndroidEmbedSurfaceHealth,
        size: (UInt32, UInt32),
        configure: (AndroidSurfaceConfiguration) -> Result<Void, AndroidSurfaceError>
    ) -> Result<Void, AndroidSurfaceError> {
        // Reject zero-sized surface configs before calling the GPU backend (`#2971`).
        if size.0 == 0 || size.1 == 0 {
            return .failure(AndroidSurfaceError(
                "surface cannot be configured with zero width or height (\(size.0)x\(size.1))"
            ))
        }
        if config.width == size.0 && config.height == size.1 {
            surfaceHealth.step(.resized)
            return .success(())
        }
        var candidate = config
        candidate.width = size.0
        candidate.height = size.1
        switch configure(candidate) {
        case .success:
            config = candidate
            surfaceHealth.step(.resized)
            return .success(())
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Chooses the swapchain `AndroidSurfaceCompositeAlphaMode` and effective runtime transparency
    /// for an Android `ANativeWindow` surface requesting `transparent`
    /// (`platform::android::surface::select_surface_alpha`, #3036).
    ///
    /// - Opaque pages keep `defaultMode` (`.auto`).
    /// - Transparent Vulkan surfaces take the offered translucent mode (`.preMultiplied`,
    ///   `.postMultiplied`, or `.inherit`), falling back to opaque when none is advertised.
    /// - Transparent GLES surfaces keep `defaultMode` while enabling runtime transparency because
    ///   GLES adapters advertise only opaque even when EGL configures 8-bit alpha + `PixelFormat.TRANSLUCENT`.
    public static func selectSurfaceAlpha(
        defaultMode: AndroidSurfaceCompositeAlphaMode,
        translucent: AndroidSurfaceCompositeAlphaMode?,
        backend: AndroidSurfaceBackend,
        transparent: Bool
    ) -> AndroidSurfaceAlpha {
        guard transparent else {
            return AndroidSurfaceAlpha(mode: defaultMode, transparent: false)
        }
        if let mode = translucent {
            return AndroidSurfaceAlpha(mode: mode, transparent: true)
        }
        if backend == .gles {
            return AndroidSurfaceAlpha(mode: defaultMode, transparent: true)
        }
        return AndroidSurfaceAlpha(mode: defaultMode, transparent: false)
    }

    /// Configures a candidate `alphaMode` before committing it into `config`, preserving the prior
    /// alpha mode if the swapchain refuses reconfiguration
    /// (`platform::android::surface::apply_alpha_config`, #3036).
    public static func applyAlphaConfig(
        _ config: inout AndroidSurfaceConfiguration,
        alpha: AndroidSurfaceAlpha,
        configure: (AndroidSurfaceConfiguration) -> Result<Void, AndroidSurfaceError>
    ) -> Result<Void, AndroidSurfaceError> {
        if config.alphaMode == alpha.mode {
            return .success(())
        }
        var candidate = config
        candidate.alphaMode = alpha.mode
        switch configure(candidate) {
        case .success:
            config = candidate
            return .success(())
        case .failure(let error):
            return .failure(error)
        }
    }
}

/// Shared Android swapchain state reused across every page in an activity's `AndroidPageStack`,
/// avoiding swapchain detach/reattach churn when pages push or pop (`platform::android::surface::AndroidSurface`).
public final class AndroidSharedSurface {
    public private(set) var config: AndroidSurfaceConfiguration?
    public private(set) var srgbBlend: Bool
    public private(set) var requestedTransparent: Bool
    public private(set) var effectiveTransparent: Bool
    public private(set) var generation: UInt64
    public private(set) var isSuspended: Bool
    public private(set) var surfaceHealth: AndroidEmbedSurfaceHealth
    public private(set) var surfacePresented = false
    public let maxTextureDimension2D: UInt32
    public var backend: AndroidSurfaceBackend
    public var supportedTranslucentAlpha: AndroidSurfaceCompositeAlphaMode?

    public var isAttached: Bool { config != nil }

    public init(
        srgbBlend: Bool = true,
        maxTextureDimension2D: UInt32 = 8192,
        backend: AndroidSurfaceBackend = .vulkan,
        supportedTranslucentAlpha: AndroidSurfaceCompositeAlphaMode? = .preMultiplied
    ) {
        self.config = nil
        self.srgbBlend = srgbBlend
        self.requestedTransparent = false
        self.effectiveTransparent = false
        self.generation = 0
        self.isSuspended = true
        self.surfaceHealth = .ready
        self.maxTextureDimension2D = max(1, maxTextureDimension2D)
        self.backend = backend
        self.supportedTranslucentAlpha = supportedTranslucentAlpha
    }

    internal func setConfigForTesting(_ config: AndroidSurfaceConfiguration?) {
        self.config = config
    }

    /// Attaches or reattaches a native surface with the requested logical viewport and density.
    /// Increments `generation` (minimum 1) so per-page renderers re-sync their target format.
    @discardableResult
    public func attach(
        viewport: Vec2,
        scale rawScale: Float,
        srgbBlend: Bool,
        transparent: Bool = false,
        configure: (AndroidSurfaceConfiguration) -> Result<Void, AndroidSurfaceError> = { _ in .success(()) }
    ) -> Result<(viewport: Vec2, scale: Float), AndroidSurfaceError> {
        config = nil
        surfacePresented = false
        let scale: Float = max(Float(1.0), rawScale.isFinite ? rawScale : Float(1.0))
        let pxW = AndroidSurfaceGuard.pixelExtent(max(1, viewport.x), scale: scale, maximum: maxTextureDimension2D)
        let pxH = AndroidSurfaceGuard.pixelExtent(max(1, viewport.y), scale: scale, maximum: maxTextureDimension2D)
        let alpha = AndroidSurfaceGuard.selectSurfaceAlpha(
            defaultMode: .auto,
            translucent: supportedTranslucentAlpha,
            backend: backend,
            transparent: transparent
        )
        if transparent && !alpha.transparent { AndroidSurfaceGuard.reportUnavailableTransparency() }
        let candidate = AndroidSurfaceConfiguration(
            width: pxW,
            height: pxH,
            srgbBlend: srgbBlend,
            alphaMode: alpha.mode,
            maxTextureDimension2D: maxTextureDimension2D
        )
        if case .failure(let error) = configure(candidate) {
            isSuspended = true
            return .failure(error)
        }
        config = candidate
        self.srgbBlend = srgbBlend
        self.requestedTransparent = transparent
        self.effectiveTransparent = alpha.transparent
        generation = max(1, generation &+ 1)
        surfaceHealth.step(.resized)
        isSuspended = viewport.x <= 0 || viewport.y <= 0
        let logical = Vec2(Float(pxW) / scale, Float(pxH) / scale)
        return .success((logical, scale))
    }

    /// Syncs the attached surface's `alphaMode` when switching between opaque and transparent
    /// pages on the shared swapchain, returning the effective runtime transparency (#3036).
    @discardableResult
    public func syncTransparent(
        _ wantTransparent: Bool,
        srgbBlend: Bool,
        configure: (AndroidSurfaceConfiguration) -> Result<Void, AndroidSurfaceError> = { _ in .success(()) }
    ) -> Bool {
        if requestedTransparent == wantTransparent {
            return effectiveTransparent
        }
        guard var attached = config else {
            requestedTransparent = wantTransparent
            effectiveTransparent = wantTransparent
            return effectiveTransparent
        }
        let alpha = AndroidSurfaceGuard.selectSurfaceAlpha(
            defaultMode: .auto,
            translucent: supportedTranslucentAlpha,
            backend: backend,
            transparent: wantTransparent
        )
        if wantTransparent && !alpha.transparent { AndroidSurfaceGuard.reportUnavailableTransparency() }
        attached.srgbBlend = srgbBlend
        if case .failure(let error) = AndroidSurfaceGuard.applyAlphaConfig(&attached, alpha: alpha, configure: configure) {
            AndroidSurfaceGuard.reportFailure("android surface refused alpha-mode reconfiguration: \(error)")
            return effectiveTransparent
        }
        config = attached
        self.srgbBlend = srgbBlend
        requestedTransparent = wantTransparent
        effectiveTransparent = alpha.transparent
        return effectiveTransparent
    }

    /// Detaches the current surface and suspends drawing without losing `generation`.
    public func detach() {
        config = nil
        surfacePresented = false
        isSuspended = true
    }

    /// Resizes the shared surface, returning the applied logical viewport and scale or `nil`
    /// when a zero-sized viewport suspends the surface.
    public func resize(
        viewport: Vec2,
        scale rawScale: Float,
        configure: (AndroidSurfaceConfiguration) -> Result<Void, AndroidSurfaceError> = { _ in .success(()) }
    ) -> (viewport: Vec2, scale: Float)? {
        guard viewport.x > 0, viewport.y > 0 else {
            isSuspended = true
            return nil
        }
        let scale: Float = max(Float(1.0), rawScale.isFinite ? rawScale : Float(1.0))
        let pxW = AndroidSurfaceGuard.pixelExtent(viewport.x, scale: scale, maximum: maxTextureDimension2D)
        let pxH = AndroidSurfaceGuard.pixelExtent(viewport.y, scale: scale, maximum: maxTextureDimension2D)
        let applied: (UInt32, UInt32)
        if var attached = config {
            isSuspended = false
            let resize = AndroidSurfaceGuard.applyResizeConfig(
                &attached,
                surfaceHealth: &surfaceHealth,
                size: (pxW, pxH),
                configure: configure
            )
            if case .failure(let error) = resize {
                AndroidSurfaceGuard.reportFailure("android surface refused its new size: \(error)")
            }
            config = attached
            applied = (attached.width, attached.height)
        } else {
            applied = (pxW, pxH)
        }
        return (Vec2(Float(applied.0) / scale, Float(applied.1) / scale), scale)
    }

    /// Acquires a frame through `AndroidSurfaceGuard.acquireGuarded`.
    public func acquire<T>(
        gpuLost: () -> Bool,
        getTexture: () -> AndroidSurfaceAcquireOutcome<T>,
        reconfigure: (AndroidSurfaceConfiguration) -> Result<Void, AndroidSurfaceError>
    ) -> AndroidSurfaceAcquire<T> {
        guard let attached = config else {
            return .missed(.unconfigured)
        }
        if attached.width == 0 || attached.height == 0 {
            return .missed(.occluded)
        }
        return AndroidSurfaceGuard.acquireGuarded(
            gpuLost: gpuLost,
            hasSurface: true,
            getTexture: getTexture,
            reconfigure: { reconfigure(attached) }
        )
    }

    /// Records a presented frame, resetting surface health back to `.ready`.
    public func markPresented() {
        surfacePresented = isAttached
        surfaceHealth.step(.presented)
    }

    /// Records a missed frame and returns whether Choreographer should retry immediately.
    @discardableResult
    public func markMissed(_ missed: AndroidSurfaceMissed) -> Bool {
        surfaceHealth.step(.missed(missed))
    }
}
