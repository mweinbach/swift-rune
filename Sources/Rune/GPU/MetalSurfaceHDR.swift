#if canImport(CoreGraphics) && canImport(Darwin)
import CoreGraphics
import Darwin

extension SurfaceColorSpace {
    /// Some SDKs can deploy to systems without all three optional symbols.
    /// Check the exported CFString before asking Core Graphics to create a tag.
    private static func dynamicTag(_ symbol: String) -> CFString? {
        guard let process = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(process) }
        guard let address = dlsym(process, symbol) else { return nil }
        return address.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee?.takeUnretainedValue()
    }

    var cgColorSpace: CGColorSpace? {
        let name: CFString
        switch self {
        case .auto: return nil
        case .srgb: name = CGColorSpace.sRGB
        case .displayP3: name = CGColorSpace.displayP3
        case .extendedSrgbLinear: name = CGColorSpace.extendedLinearSRGB
        case .extendedSrgb: name = CGColorSpace.extendedSRGB
        case .extendedDisplayP3, .bt2100Pq, .bt2100Hlg:
            guard let symbolName, let tag = Self.dynamicTag(symbolName) else { return nil }
            name = tag
        }
        return CGColorSpace(name: name)
    }
}

extension SurfaceHDRSupport {
    public static let native = Self(
        bt2100: SurfaceColorSpace.bt2100Pq.cgColorSpace != nil && SurfaceColorSpace.bt2100Hlg.cgColorSpace != nil,
        extendedDisplayP3: SurfaceColorSpace.extendedDisplayP3.cgColorSpace != nil
    )
}
#endif

#if canImport(Metal) && canImport(QuartzCore) && (os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
import Foundation
@preconcurrency import QuartzCore

extension EdrMetadata {
    public static var isAvailable: Bool { CAEDRMetadata.isAvailable }

    var native: CAEDRMetadata? {
        guard isValid, Self.isAvailable else { return nil }
        switch self {
        case let .hdr10(minimum, maximum, scale):
            return CAEDRMetadata.hdr10(minLuminance: minimum, maxLuminance: maximum, opticalOutputScale: scale)
        case let .hdr10Raw(display, content, scale):
            return CAEDRMetadata.hdr10(displayInfo: display.map { Data($0) }, contentInfo: content.map { Data($0) },
                                       opticalOutputScale: scale)
        case .hlg: return .hlg
        case let .hlgWithAmbientViewingEnvironment(payload):
            if #available(macOS 14, iOS 17, tvOS 17, visionOS 1, *) {
                return CAEDRMetadata.hlg(ambientViewingEnvironment: Data(payload))
            }
            return nil
        }
    }
}

/// Shared by standalone Metal surfaces and Rune's window host. An invalid
/// payload leaves the current metadata undisturbed. A nil payload clears it.
public enum MetalSurfaceHDR {
    @discardableResult
    public static func setEdrMetadata(_ metadata: EdrMetadata?, on layer: CAMetalLayer) -> Bool {
        if let metadata {
            guard let native = metadata.native else { return false }
            layer.edrMetadata = native
        } else if layer.edrMetadata != nil {
            layer.edrMetadata = nil
        }
        return true
    }

    static func apply(_ tag: CGColorSpace?, wantsEDR: Bool, to layer: CAMetalLayer) {
        if layer.wantsExtendedDynamicRangeContent != wantsEDR {
            layer.wantsExtendedDynamicRangeContent = wantsEDR
        }
        if !wantsEDR { setEdrMetadata(nil, on: layer) }
        layer.colorspace = tag
    }
}
#endif
