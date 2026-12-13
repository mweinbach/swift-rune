#if canImport(Metal) && canImport(QuartzCore) && (os(macOS) || os(iOS))
import Foundation
@preconcurrency import Metal
@preconcurrency import QuartzCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

public enum MetalTimeoutReason: Sendable, Equatable {
    case slotBusy
    case nextDrawableNil
}

/// Standalone Core Animation presentation for a Metal upload queue. One
/// owner encodes and presents. Layer inspection reaches AppKit and UIKit
/// only from the main thread, including for an independently hosted layer.
public final class MetalSurface {
    public enum Status: Sendable, Equatable {
        case good, timeout, occluded, unconfigured, lost
    }

    public struct Configuration: Sendable, Equatable {
        public var width: UInt32
        public var height: UInt32
        public var format: GpuTextureFormat
        public var colorSpace: SurfaceColorSpace
        public var usage: GpuTextureUsage
        public var alphaMode: SurfaceCompositeAlphaMode
        public var desiredMaximumFrameLatency: Int
        public var vsync: Bool

        public init(
            width: UInt32, height: UInt32, format: GpuTextureFormat = .bgra8Unorm,
            colorSpace: SurfaceColorSpace = .auto, usage: GpuTextureUsage = .renderAttachment,
            alphaMode: SurfaceCompositeAlphaMode = .opaque, desiredMaximumFrameLatency: Int = 2,
            vsync: Bool = true
        ) {
            self.width = width
            self.height = height
            self.format = format
            self.colorSpace = colorSpace
            self.usage = usage
            self.alphaMode = alphaMode
            self.desiredMaximumFrameLatency = desiredMaximumFrameLatency
            self.vsync = vsync
        }
    }

    /// Own a drawable only through presentation or discard. Even in a
    /// transaction, commit the rendering work before asking CA to present.
    public final class Frame {
        private var drawable: CAMetalDrawable?
        private let queue: MetalUploadQueue
        public let surfaceID: UInt64
        public let transaction: Bool

        fileprivate init(_ drawable: CAMetalDrawable, queue: MetalUploadQueue, id: UInt64, transaction: Bool) {
            self.drawable = drawable
            self.queue = queue
            surfaceID = id
            self.transaction = transaction
        }

        public var texture: MTLTexture? { drawable?.texture }

        @discardableResult
        public func present(_ recording: MetalRecordedCommands) throws -> UInt64 {
            guard let drawable, queue.ownsOpen(recording) else {
                throw GpuValidationError("Expected an unpresented drawable and an open recording from its queue")
            }
            let commands = recording.commandBuffer
            if !transaction { commands.present(drawable) }
            let serial = try queue.submit([recording], surfaceID: surfaceID)
            if transaction {
                commands.waitUntilScheduled()
                drawable.present()
            }
            self.drawable = nil
            return serial
        }

        public func discard() throws {
            guard drawable != nil else { return }
            drawable = nil
            if queue.hasPendingUploads { try queue.submit() }
        }

        deinit { try? discard() }
    }

    /// This reference crosses the synchronous isolation check only to
    /// inspect the hosting view on the main actor.
    private final class HostLayer: @unchecked Sendable {
        let layer: CAMetalLayer
        #if os(macOS)
        let windowCache = MetalWindowCache<CALayer, NSObject, NSObject>()
        #endif
        init(_ layer: CAMetalLayer) { self.layer = layer }

        @MainActor
        private func host<View>(_ type: View.Type) -> View? {
            var candidate: CALayer? = layer
            while let current = candidate {
                if let view = current.delegate as? View { return view }
                candidate = current.superlayer
            }
            return nil
        }

        @MainActor
        func hdrInfo() -> DisplayHdrInfo {
            #if os(macOS)
            guard let screen = host(NSView.self)?.window?.screen else { return .init() }
            return .init(current: Double(screen.maximumExtendedDynamicRangeColorComponentValue),
                         potential: Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue),
                         reference: Double(screen.maximumReferenceExtendedDynamicRangeColorComponentValue))
            #elseif os(iOS)
            guard let screen = host(UIView.self)?.window?.windowScene?.screen else { return .init() }
            return .init(current: Double(screen.currentEDRHeadroom), potential: Double(screen.potentialEDRHeadroom))
            #endif
        }

        @MainActor
        func occluded() -> Bool {
            #if os(macOS)
            return autoreleasepool {
                let windowSelector = #selector(getter: NSView.window)
                let occlusionSelector = #selector(getter: NSWindow.occlusionState)
                return windowCache.occluded(
                    layer, parent: { $0.superlayer }, delegate: { $0.delegate as? NSObject },
                    hasWindow: { $0.responds(to: windowSelector) },
                    window: { object in
                        if let view = object as? NSView { return view.window }
                        return object.perform(windowSelector)?.takeUnretainedValue() as? NSObject
                    },
                    supportsOcclusion: { $0.responds(to: occlusionSelector) },
                    isOccluded: { object in
                        if let window = object as? NSWindow {
                            return !window.occlusionState.contains(.visible)
                        }
                        guard let raw = object.value(forKey: "occlusionState") as? NSNumber else {
                            return false
                        }
                        return !NSWindow.OcclusionState(rawValue: raw.uintValue).contains(.visible)
                    }
                )
            }
            #else
            return false
            #endif
        }
    }

    public static let usages: GpuTextureUsage = [.renderAttachment, .copySrc, .copyDst, .textureBinding]
    public static let alphaModes: [SurfaceCompositeAlphaMode] = [.opaque, .postMultiplied]
    public let surfaceID = DeviceKey.next().rawValue
    private let hostLayer: HostLayer
    public var layer: CAMetalLayer { hostLayer.layer }
    public private(set) var configuration: Configuration?
    var compactWideColorRequested = false
    public private(set) var compactWideColor: CompactWideColorFormat?
    public private(set) var status: Status = .unconfigured

    private var automaticTag: CGColorSpace?
    private var queue: MetalUploadQueue?
    private var wake: GpuPaceWake?
    private var timeout: MetalTimeoutReason?
    private var maxInFlight = 2

    public init(layer: CAMetalLayer) { hostLayer = HostLayer(layer) }

    // Read-only inspection can be requested from a draw worker. Mirror
    // Metal's one-time diagnostic and leave native UI inspection to main.
    private static let warnOffMainDisplay: Void = {
        FileHandle.standardError.write(Data("rune: MetalSurface.displayHdrInfo called off the main thread, returning empty display info.\n".utf8))
    }()
    #if os(macOS)
    private static let warnOffMainOcclusion: Void = {
        FileHandle.standardError.write(Data("rune: MetalSurface.getCurrentTexture called off the main thread, skipping AppKit occlusion.\n".utf8))
    }()
    #endif

    public func displayHdrInfo() -> DisplayHdrInfo {
        guard Thread.isMainThread else {
            _ = Self.warnOffMainDisplay
            return .init()
        }
        let host = hostLayer
        return MainActor.assumeIsolated { host.hdrInfo() }
    }

    public var isOccluded: Bool {
        guard Thread.isMainThread else {
            #if os(macOS)
            _ = Self.warnOffMainOcclusion
            #endif
            return false
        }
        let host = hostLayer
        return MainActor.assumeIsolated { host.occluded() }
    }

    public func withLayer<R>(_ body: (CAMetalLayer) throws -> R) rethrows -> R {
        try body(layer)
    }

    @discardableResult
    public func setFrameSlotWake(_ callback: (@Sendable () -> Void)?) -> Bool {
        setPaceWake(callback.map { GpuPaceWake($0) })
        return true
    }

    @discardableResult
    public func setFrameSlotWakeTicketed(
        ticket: @escaping @Sendable () -> UInt64, wake: @escaping @Sendable (UInt64) -> Void
    ) -> Bool {
        setPaceWake(GpuPaceWake(ticket: ticket, wake: wake))
        return true
    }

    public func setPaceWake(_ wake: GpuPaceWake?) {
        self.wake = wake
        queue?.cancelPaceWake(surfaceID: surfaceID)
    }

    public func takeFrameTimeoutReason() -> MetalTimeoutReason? {
        defer { timeout = nil }
        return timeout
    }

    @discardableResult
    public func setEdrMetadata(_ metadata: EdrMetadata?) -> Bool {
        MetalSurfaceHDR.setEdrMetadata(metadata, on: layer)
    }

    public func configure(_ queue: MetalUploadQueue, _ config: Configuration) throws {
        guard SurfaceHDRSupport.formats.contains(config.format), let format = config.format.metalPixelFormat else {
            throw GpuValidationError("Unsupported Metal drawable format")
        }
        guard config.width > 0, config.height > 0, !config.usage.isEmpty,
              Self.usages.isSuperset(of: config.usage) else {
            throw GpuValidationError("Invalid Metal drawable extent or usage")
        }
        try SurfaceHDRSupport.native.validate(config.colorSpace, format: config.format)
        let compact = CompactWideColorFormat.resolve(
            compact: compactWideColorRequested, supportsBgr10Xr: supportsBgr10Xr(queue.device),
            format: config.format, alphaMode: config.alphaMode, colorSpace: config.colorSpace
        )
        let tag = (compact?.layerColorSpace ?? config.colorSpace).cgColorSpace
        if config.colorSpace != .auto && tag == nil {
            throw GpuValidationError("Core Graphics could not create the requested color space")
        }
        // A host-provided nil tag is meaningful, so consult the previous
        // configuration to distinguish it from a never-overridden color space.
        let saved = configuration.map { $0.colorSpace != .auto } == true ? automaticTag : layer.colorspace
        automaticTag = config.colorSpace == .auto ? nil : saved
        self.queue?.cancelPaceWake(surfaceID: surfaceID)
        #if os(macOS)
        hostLayer.windowCache.invalidate()
        #endif
        self.queue = queue
        configuration = config
        maxInFlight = min(2, max(1, config.desiredMaximumFrameLatency))
        status = .good
        timeout = nil
        layer.device = queue.device
        compactWideColor = compact?.pixelFormat == nil ? nil : compact
        layer.pixelFormat = compactWideColor?.pixelFormat ?? format
        MetalSurfaceHDR.apply(tag ?? saved, wantsEDR: config.colorSpace.wantsEDR, to: layer)
        layer.framebufferOnly = config.usage == .renderAttachment
        if config.alphaMode == .auto || Self.alphaModes.contains(config.alphaMode) {
            layer.isOpaque = !config.alphaMode.isTranslucent
        }
        layer.maximumDrawableCount = maxInFlight + 1
        layer.drawableSize = CGSize(width: CGFloat(config.width), height: CGFloat(config.height))
        #if os(macOS) && !targetEnvironment(macCatalyst)
        layer.allowsNextDrawableTimeout = true
        layer.displaySyncEnabled = config.vsync
        #endif
    }

    public func getCurrentTexture() -> Frame? {
        timeout = nil
        guard let queue else { status = .unconfigured; return nil }
        guard queue.retirement.lostReason == nil else { status = .lost; return nil }
        guard !isOccluded else { status = .occluded; return nil }
        let transaction = layer.presentsWithTransaction
        if transaction {
            queue.pace(surfaceID: surfaceID, maxInFlight: maxInFlight)
        } else if queue.tryPace(surfaceID: surfaceID, maxInFlight: maxInFlight, wake: wake) != nil {
            LiveFrameLog.current?.slotBusy()
            timeout = .slotBusy
            status = .timeout
            return nil
        }
        guard let drawable = autoreleasepool(invoking: { layer.nextDrawable() }) else {
            if !transaction, let target = queue.retirement.oldestInFlight(surfaceID: surfaceID) {
                queue.retirement.armPaceWake(surfaceID: surfaceID, target: target, wake: wake)
            }
            LiveFrameLog.current?.nextDrawableNil()
            timeout = .nextDrawableNil
            status = .timeout
            return nil
        }
        queue.cancelPaceWake(surfaceID: surfaceID)
        status = .good
        return Frame(drawable, queue: queue, id: surfaceID, transaction: transaction)
    }

    deinit { queue?.cancelPaceWake(surfaceID: surfaceID) }
}
#endif
