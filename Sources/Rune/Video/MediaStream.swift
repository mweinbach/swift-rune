import Foundation

/// Random-access media bytes. An implementation may be read by several decoders concurrently.
public protocol ByteStream: Sendable {
    var length: UInt64 { get }
    var mime: String { get }
    var ext: String { get }

    /// Fill up to the size of the destination and return the byte count, or zero at EOF.
    func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) throws -> Int
}

public extension ByteStream {
    var isEmpty: Bool { length == 0 }
}

private struct MemoryByteStream: ByteStream {
    let bytes: Data
    let mime: String
    let ext: String

    var length: UInt64 { UInt64(bytes.count) }

    func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Int {
        guard offset < length, !destination.isEmpty else { return 0 }
        let start = bytes.startIndex + Int(offset)
        let count = min(destination.count, bytes.endIndex - start)
        return bytes.copyBytes(to: destination, from: start..<(start + count))
    }
}

/// A handle shares its identity and storage across copies. Independent handles stay distinct
/// even for identical bytes, so decoders never alias two different stream providers.
public final class MediaStream: ByteStream, Hashable, CustomStringConvertible {
    public let id = UUID()
    private let provider: any ByteStream
    public let ext: String
    public var mime: String { provider.mime }
    public var length: UInt64 { provider.length }

    public init(_ provider: any ByteStream) {
        self.provider = provider
        // Preserve a custom provider's exact hint. Content detection still
        // compares extensions case-insensitively.
        ext = provider.ext
    }

    public static func fromBytes(_ bytes: Data, mime: String, ext: String) -> MediaStream {
        let normalized = ext.trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "." }).lowercased()
        return MediaStream(MemoryByteStream(bytes: bytes, mime: mime, ext: normalized))
    }

    public static func fromBytes(_ bytes: [UInt8], mime: String, ext: String) -> MediaStream {
        fromBytes(Data(bytes), mime: mime, ext: ext)
    }

    public static func == (lhs: MediaStream, rhs: MediaStream) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public var description: String {
        "MediaStream(id: \(id), length: \(length), mime: \(mime), ext: \(ext))"
    }

    internal var url: URL {
        // The hint may come from an untrusted container. Never let it change the authority or path.
        let valid = !ext.isEmpty && ext.utf8.count <= 16 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return URL(string: "rune-stream://\(id.uuidString.lowercased()).\(valid ? ext : "bin")")!
    }

    public func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) throws -> Int {
        let total = length
        guard offset < total, !destination.isEmpty else { return 0 }
        let count = min(destination.count, Int(clamping: total - offset))
        let result = try provider.read(at: offset, into: UnsafeMutableRawBufferPointer(rebasing: destination[..<count]))
        guard (0...count).contains(result) else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    /// AVFoundation starts with tiny probes and may request the rest of a large resource.
    /// Reuse a single bounded scratch buffer and allow short reads from custom providers.
    internal func forEachChunk(from offset: UInt64 = 0, count: UInt64? = nil, _ consume: (Data) throws -> Void) throws {
        let total = length
        guard offset < total else { return }
        var remaining = min(count ?? UInt64.max, total - offset)
        var buffer = [UInt8](repeating: 0, count: Int(min(remaining, 128 * 1024)))
        var position = offset
        while remaining > 0 {
            let readCount = try buffer.withUnsafeMutableBytes { raw in
                let size = min(raw.count, Int(clamping: remaining))
                return try read(at: position, into: UnsafeMutableRawBufferPointer(rebasing: raw[..<size]))
            }
            guard readCount > 0 else { throw CocoaError(.fileReadCorruptFile) }
            try consume(Data(buffer.prefix(readCount)))
            remaining -= UInt64(readCount)
            position += UInt64(readCount)
        }
    }

    /// A decoder requiring the complete compressed container must see the
    /// advertised length, including when a provider returns short reads.
    internal func readToEnd() throws -> Data {
        guard Int(exactly: length) != nil else { throw CocoaError(.fileReadTooLarge) }
        var output = Data()
        try forEachChunk { output.append($0) }
        return output
    }

    /// Prefer a known extension, then a MIME hint without any codec parameters.
    internal var contentType: String {
        switch ext.lowercased() {
        case "mp4", "m4v", "mp4v": return "public.mpeg-4"
        case "mov", "qt": return "com.apple.quicktime-movie"
        case "mp3", "mp2", "mpga": return "public.mp3"
        case "wav", "wave": return "com.microsoft.waveform-audio"
        case "m4a", "m4b", "m4p": return "public.mpeg-4-audio"
        case "aac": return "public.aac-audio"
        case "aif", "aiff", "aifc": return "public.aiff-audio"
        case "flac": return "org.xiph.flac"
        case "caf": return "com.apple.coreaudio-format"
        case "3gp", "3gpp": return "public.3gpp"
        case "3g2", "3gp2": return "public.3gpp2"
        default: break
        }
        switch mime.prefix(while: { $0 != ";" }).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "video/mp4": return "public.mpeg-4"
        case "video/quicktime": return "com.apple.quicktime-movie"
        case "audio/mp4", "audio/m4a", "audio/x-m4a": return "public.mpeg-4-audio"
        case "audio/mpeg", "audio/mp3": return "public.mp3"
        case "audio/wav", "audio/wave", "audio/x-wav": return "com.microsoft.waveform-audio"
        case "audio/aiff", "audio/x-aiff": return "public.aiff-audio"
        case "audio/flac", "audio/x-flac": return "org.xiph.flac"
        case "audio/aac": return "public.aac-audio"
        default: return "public.data"
        }
    }
}

extension MediaRequest {
    static func validateHeaders(_ headers: [(name: String, value: String)]) throws {
        for (name, value) in headers {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !name.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 || $0 == 58 }) else {
                throw NativeSurfaceError.importFailed("invalid HTTP request header name")
            }
            guard !value.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) else {
                throw NativeSurfaceError.importFailed("invalid HTTP request header value for '\(trimmed)'")
            }
        }
    }
}

extension MediaSource {
    /// Validate local references before opening even the four-byte container probe.
    func validateAppleAsset(headers: [(String, String)], allowMissing: Bool = false) throws {
        try MediaRequest.validateHeaders(headers)
        let url = locationURL
        if case .file = self, !url.isFileURL {
            throw NativeSurfaceError.importFailed("invalid media file URL")
        }
        guard url.isFileURL else { return }
        if let host = url.host, !host.isEmpty, host.lowercased() != "localhost" {
            throw NativeSurfaceError.importFailed("unsupported file URL host")
        }
        guard !url.path.isEmpty, !url.path.utf8.contains(0) else {
            throw NativeSurfaceError.importFailed("invalid media path")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            if allowMissing { return }
            throw NativeSurfaceError.importFailed("no such file: \(url.path)")
        }
        let file = url.resolvingSymlinksInPath()
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw NativeSurfaceError.importFailed("not a file: \(url.path)")
        }
    }
}

#if canImport(AVFoundation) && !os(watchOS)
@preconcurrency import AVFoundation
import ObjectiveC

extension MediaSource {
    /// All Apple readers share the same local-reference restrictions and stream lifetime.
    func makeAVAsset(url: URL, headers: [(String, String)], precise: Bool = false) -> AVURLAsset {
        var options: [String: Any] = [:]
        if precise { options[AVURLAssetPreferPreciseDurationAndTimingKey] = true }
        if isFile || isStream {
            options[AVURLAssetReferenceRestrictionsKey] = AVAssetReferenceRestrictions.forbidAll.rawValue
            #if os(macOS)
            options[AVURLAssetShouldSupportAliasDataReferencesKey] = false
            #endif
        } else if !headers.isEmpty {
            var fields: [String: String] = [:]
            for (name, value) in headers { fields[name] = value }
            options["AVURLAssetHTTPHeaderFieldsKey"] = fields
        }
        let asset = AVURLAsset(url: url, options: options.isEmpty ? nil : options)
        if case .stream(let stream) = self { MediaStreamLoader.attach(stream, to: asset) }
        return asset
    }
}

private nonisolated(unsafe) var mediaStreamLoaderKey: UInt8 = 0

/// Keep the weak resource-loader delegate and its serial queue alive with the asset. This
/// includes every AVAssetReader, AVPlayerItem and poster/thumbnail generator retaining it.
internal final class MediaStreamLoader: NSObject, AVAssetResourceLoaderDelegate {
    private let stream: MediaStream
    private let queue = DispatchQueue(label: "Rune.media.stream")

    private init(_ stream: MediaStream) {
        self.stream = stream
    }

    static func attach(_ stream: MediaStream, to asset: AVURLAsset) {
        let loader = MediaStreamLoader(stream)
        objc_setAssociatedObject(asset, &mediaStreamLoaderKey, loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == stream.url else { return false }
        if let info = request.contentInformationRequest {
            let type = stream.contentType
            if type == "public.data", let allowed = info.allowedContentTypes, !allowed.contains(type) {
                info.contentType = allowed.first ?? type
            } else {
                info.contentType = type
            }
            info.contentLength = Int64(clamping: stream.length)
            info.isByteRangeAccessSupported = true
            info.isEntireLengthAvailableOnDemand = true
        }
        do {
            if let data = request.dataRequest {
                let start = UInt64(clamping: data.currentOffset)
                let count = data.requestsAllDataToEndOfResource ? nil : UInt64(clamping: data.requestedLength)
                try stream.forEachChunk(from: start, count: count) { bytes in
                    if request.isCancelled { throw CancellationError() }
                    data.respond(with: bytes)
                }
            }
            if !request.isCancelled { request.finishLoading() }
        } catch {
            if !request.isCancelled { request.finishLoading(with: error) }
        }
        return true
    }
}
#endif
