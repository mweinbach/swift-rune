// crates/rune/src/platform/embed/options.rs
import Foundation

/// Surface policy for an embedded layer. Existing EmbedHostConfig users can
/// still set the initial size and scroll forwarding independently.
public struct LayerHostOptions: Equatable, Sendable {
    public static let `default` = Self()
    public private(set) var isTransparent = false
    public private(set) var requestedFrameLatency: UInt32?

    /// Override the app's frame latency for this host. Metal allows two or
    /// three drawables, including the one currently displayed.
    public func frameLatency(_ frames: UInt32) -> Self {
        var copy = self
        copy.requestedFrameLatency = min(max(frames, 1), 2)
        return copy
    }

    public init() {}

    /// Composite unpainted pixels as transparent black using grayscale text.
    public func transparent(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isTransparent = enabled
        return copy
    }
}

public enum EmbedError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    case transparentUnsupported
    case surface(String)

    public var description: String {
        switch self {
        case .transparentUnsupported: "embedded surface does not support transparent alpha compositing"
        case .surface(let message): message
        }
    }
    public var errorDescription: String? { description }

    static func wrapping<T>(_ body: () throws -> T) throws(EmbedError) -> T {
        do { return try body() }
        catch let error as EmbedError { throw error }
        catch { throw .surface(String(describing: error)) }
    }
}

enum EmbedAlphaMode: Equatable, Sendable {
    case auto, opaque, preMultiplied, postMultiplied, inherit
}

func selectEmbedAlphaMode(transparent: Bool, supported: [EmbedAlphaMode]) throws(EmbedError) -> EmbedAlphaMode {
    if !transparent { return supported.contains(.opaque) ? .opaque : .auto }
    if supported.contains(.preMultiplied) { return .preMultiplied }
    if supported.contains(.postMultiplied) { return .postMultiplied }
    throw .transparentUnsupported
}

extension LayerHost {
    /// The requested policy survives suspend, resize and native surface replacement.
    public var isTransparent: Bool { config.transparentBackground }

    func configureEmbedAlpha() {
        runtime.setTransparent(isTransparent)
        if isTransparent { runtime.setSubpixelOrder(.flat) }
    }

    /// A detached layer host. The first native attachment checks support
    /// for transparent composition before drawing the runtime.
    public convenience init(spec: AppSpec<State>, scale: Float = 2, dark: Bool = true,
                            reducedMotion: Bool = false, options: LayerHostOptions, waker: Waker = Waker()) throws(EmbedError) {
        let config = EmbedHostConfig(transparentBackground: options.isTransparent, initialSize: spec.size,
                                     frameLatency: options.requestedFrameLatency)
        #if canImport(Metal) && canImport(QuartzCore)
        do {
            try self.init(spec: spec, scale: scale, dark: dark, reducedMotion: reducedMotion, config: config, waker: waker)
        } catch { throw .surface(String(describing: error)) }
        #else
        self.init(spec: spec, scale: scale, dark: dark, reducedMotion: reducedMotion, config: config, waker: waker)
        #endif
    }
}
