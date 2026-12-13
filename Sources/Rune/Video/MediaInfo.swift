import Foundation
#if canImport(AVFoundation) && !os(watchOS)
@preconcurrency import AVFoundation
#endif

/// RGB primaries of an image or video track. Image byte storage uses the sRGB transfer curve.
public enum ColorGamut: String, Sendable, Hashable, Codable {
    case srgb
    case displayP3
    case bt2020
}

/// Synchronous media metadata, available without constructing a Player or generating a poster.
/// File and network access can block, so use a background worker for interactive applications.
public struct MediaInfo: Sendable, Equatable {
    public let duration: Double?
    public let frameDuration: Double?
    public let naturalSize: (UInt32, UInt32)?
    public let hasSound: Bool
    public let gamut: ColorGamut

    public init() {
        self.init(meta: VideoMeta())
    }

    /// The probe describes a wide-gamut display requirement, independent
    /// of the original transfer curve and the surface's native primaries.
    internal static func gamutFromCICPPrimaries(_ code: Int32) -> ColorGamut {
        switch code {
        case 9, 11, 12: return .displayP3
        default: return .srgb
        }
    }

    internal init(meta: VideoMeta, gamut: ColorGamut = .srgb) {
        duration = meta.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        frameDuration = meta.reportedFrameDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        naturalSize = meta.size.flatMap { $0.0 > 0 && $0.1 > 0 ? $0 : nil }
        hasSound = meta.hasSound
        self.gamut = gamut
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.duration == rhs.duration && lhs.frameDuration == rhs.frameDuration
            && lhs.naturalSize?.0 == rhs.naturalSize?.0 && lhs.naturalSize?.1 == rhs.naturalSize?.1
            && lhs.hasSound == rhs.hasSound && lhs.gamut == rhs.gamut
    }

    public static func probe(_ source: MediaSource) throws -> MediaInfo {
        try MediaRequest(source: source).probe()
    }

    public static func probe(_ url: URL) throws -> MediaInfo {
        try probe(url.isFileURL ? .file(url) : .url(url))
    }

    public static func probe(_ stream: MediaStream) throws -> MediaInfo {
        try probe(.stream(stream))
    }

    public static func probe(_ pathOrURL: String) throws -> MediaInfo {
        try probe(.parse(pathOrURL))
    }
}

public func probeMedia(_ source: MediaSource) throws -> MediaInfo {
    try MediaInfo.probe(source)
}

public func probeMedia(_ url: URL) throws -> MediaInfo {
    try MediaInfo.probe(url)
}

public func probeMedia(_ stream: MediaStream) throws -> MediaInfo {
    try MediaInfo.probe(stream)
}

public func probeMedia(_ pathOrURL: String) throws -> MediaInfo {
    try MediaInfo.probe(pathOrURL)
}

public extension MediaRequest {
    /// Probe all playable tracks, carrying the same HTTP headers as playback.
    func probe() throws -> MediaInfo {
        #if canImport(AVFoundation) && !os(watchOS)
        try source.validateAppleAsset(headers: headers)
        if let reason = Player.unsupportedFormatReason(for: source) {
            throw NativeSurfaceError.importFailed(reason)
        }
        #endif
        let url = source.locationURL
        if url.isFileURL, let host = url.host, !host.isEmpty, host.lowercased() != "localhost" {
            throw NativeSurfaceError.importFailed("unsupported file URL host")
        }
        #if os(Windows) && canImport(CRuneMedia)
        try WindowsMediaSource.validate(self)
        #elseif canImport(CRuneMedia)
        if url.isFileURL {
            guard !url.path.utf8.contains(0) else { throw NativeSurfaceError.importFailed("invalid media path") }
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw NativeSurfaceError.importFailed("no such file: \(url.path)")
            }
            let resolved = url.resolvingSymlinksInPath()
            guard (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw NativeSurfaceError.importFailed("not a file: \(url.path)")
            }
        }
        #endif
        #if canImport(AVFoundation) && !os(watchOS)
        let asset = source.makeAVAsset(url: url, headers: headers, precise: true)
        let (meta, _, gamut) = try Player.readAssetMetadata(asset, requestedKind: .video, inferAudio: true, inspectDisplay: true)
        return MediaInfo(meta: meta, gamut: gamut)
        #elseif os(Android)
        let resolved = try AndroidMedia.resolve(source, headers: headers)
        let status = try AndroidPlayers.shared.factory().probeMetadata(resolved, headers: headers, videoEnabled: true)
        let kind: MediaKind = status.width > 0 && status.height > 0 ? .video : .audio
        return MediaInfo(meta: try status.metadata(kind: kind))
        #elseif os(Linux) && canImport(CRuneMedia)
        let decoder = try DesktopMediaDecoder(source: DesktopMediaSource(request: self),
                                              kind: .video, headless: true, inferAudio: true)
        return MediaInfo(meta: decoder.meta, gamut: decoder.probeGamut)
        #elseif canImport(CRuneMedia)
        let decoder = try DesktopMediaDecoder(source: DesktopMediaSource(request: self),
                                              kind: .video, headless: true, packedRGB: false, inferAudio: true, probeOnly: true)
        return MediaInfo(meta: decoder.meta)
        #else
        throw NativeSurfaceError.importFailed("media probing isn't supported on this platform yet")
        #endif
    }
}
