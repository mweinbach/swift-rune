import Foundation

/// A page-owned VideoFrame, ImageBitmap, canvas or decoded HTML video. The
/// page holds the JS object and Swift holds a lease. Copies and exported
/// frames keep the same lease until the last reader drops it.
public struct WebExternalImage: Sendable {
    private final class Owner: @unchecked Sendable {
        let id: UInt32
        let kind: WebExternalImageKind
        let originalSize: SIMD2<UInt32>
        let lock = NSLock()
        var close: Bool
        var current: SIMD2<UInt32>
        let release = FrameReleaseSlot()
        let unbind: @Sendable (UInt32, Bool) -> Void

        init(id: UInt32, kind: WebExternalImageKind, size: SIMD2<UInt32>,
             unbind: @escaping @Sendable (UInt32, Bool) -> Void) {
            self.id = id
            self.kind = kind
            self.originalSize = size
            self.current = size
            self.close = kind.defaultCloseOnDrop
            self.unbind = unbind
        }

        deinit {
            unbind(id, close)
            withExtendedLifetime(release.take()) {}
        }
    }

    private let owner: Owner
    var externalID: UInt32 { owner.id }
    public var size: SIMD2<UInt32> { owner.originalSize }
    public var kind: WebExternalImageKind { owner.kind }
    public var format: SurfacePixelFormat { .rgba }
    public var isCloseOnDrop: Bool { owner.lock.withLock { owner.close } }
    public private(set) var color = SurfaceColorInfo.srgb
    public private(set) var hdrPeakNits: Float?
    public private(set) var premultipliedAlpha = false
    public private(set) var flipY = false

    init(id: UInt32, size: SIMD2<UInt32>, kind: WebExternalImageKind,
         unbind: @escaping @Sendable (UInt32, Bool) -> Void) throws {
        guard id != 0 else { throw NativeSurfaceError.importFailed("invalid web external image handle") }
        do {
            try validateWebExternalSize(size)
        } catch {
            unbind(id, kind.defaultCloseOnDrop)
            throw error
        }
        owner = Owner(id: id, kind: kind, size: size, unbind: unbind)
    }

    public func currentSize() throws -> SIMD2<UInt32> {
        try validateWebExternalSize(owner.lock.withLock { owner.current })
    }

    func observeSize(_ size: SIMD2<UInt32>) {
        owner.lock.withLock { owner.current = size }
    }

    /// Closing applies to the shared resource. VideoFrame closes by default.
    /// A reusable ImageBitmap closes only when explicitly requested.
    public func closeOnDrop(_ close: Bool) -> Self {
        owner.lock.withLock { owner.close = close && kind.supportsClose }
        return self
    }

    public func withColor(_ color: SurfaceColorInfo) -> Self {
        var copy = self
        copy.color = color
        return copy
    }

    public func withHDRPeakNits(_ peak: Float) -> Self {
        var copy = self
        copy.hdrPeakNits = SurfaceHDR.sanitizePeakNits(peak)
        return copy
    }

    public func withPremultipliedAlpha(_ value: Bool) -> Self {
        var copy = self
        copy.premultipliedAlpha = value
        return copy
    }

    public func withFlipY(_ value: Bool) -> Self {
        var copy = self
        copy.flipY = value
        return copy
    }

    public func onRelease(_ callback: @escaping @Sendable () -> Void) -> Self {
        attachRelease(FrameRelease(callback))
        return self
    }

    func attachRelease(_ release: FrameRelease) {
        owner.release.attach(release)
    }
}

#if os(WASI)
extension NativeSurface {
    public func pushWebExternal(_ image: WebExternalImage, frameId: UInt64) throws {
        try pushWebExternalOriented(image, frameId: frameId, orient: .up)
    }

    public func pushWebExternalOriented(_ image: WebExternalImage, frameId: UInt64, orient: Orient) throws {
        try pushGPUFrameOriented(.fromWebExternalImage(image), orient: orient, frameId: frameId)
    }
}
#endif
