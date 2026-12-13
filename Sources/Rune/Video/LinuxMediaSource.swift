#if os(Linux) && canImport(CRuneMedia)
import Foundation

/// Syntax checks are side-effect free and can run when a handle is built.
/// Path resolution stays with the worker opening the native pipeline.
internal enum LinuxMediaSource {
    static func validate(_ request: MediaRequest) throws {
        try DesktopMediaSource.validateHeaders(request.headers)
        switch request.source {
        case .file(let file):
            let path = file.relativePath
            guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NativeSurfaceError.importFailed("media path is empty")
            }
            guard !path.utf8.contains(0) else { throw NativeSurfaceError.importFailed("media path contains NUL") }
        case .url(let url):
            _ = try validateURL(url.absoluteString)
        case .stream(let stream):
            guard !stream.isEmpty else { throw NativeSurfaceError.importFailed("media stream is empty") }
        }
    }

    static func validateURL(_ raw: String) throws -> String {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { throw NativeSurfaceError.importFailed("media URL is empty") }
        if (url.removingPercentEncoding ?? url).utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) {
            throw NativeSurfaceError.importFailed("media URL contains invalid control characters")
        }
        guard let separator = url.range(of: "://") else {
            throw NativeSurfaceError.importFailed("media URL is missing a scheme")
        }
        let rest = url[separator.upperBound...]
        let scheme = url[..<separator.lowerBound].lowercased()
        switch scheme {
        case "https", "http", "rtsp", "rtsps", "rtp", "udp":
            guard !rest.isEmpty, rest.first != "/" else {
                throw NativeSurfaceError.importFailed("media URL has an empty host")
            }
            return url
        case "file":
            if rest.hasPrefix("/") { return url }
            if rest.lowercased().hasPrefix("localhost/") { return "file:///" + rest.dropFirst(10) }
            throw NativeSurfaceError.importFailed("unsupported file URL host")
        default: throw NativeSurfaceError.importFailed("unsupported media URL scheme '\(scheme)'")
        }
    }

    static func percentEncodeFilePath(_ path: String) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var bytes = Array("file://".utf8)
        if !path.hasPrefix("/") { bytes.append(47) }
        for byte in path.utf8 {
            switch byte {
            case 48...57, 65...90, 97...122, 45, 46, 47, 95, 126: bytes.append(byte)
            default: bytes.append(37); bytes.append(hex[Int(byte >> 4)]); bytes.append(hex[Int(byte & 15)])
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func resolve(_ source: MediaSource) throws -> URL {
        if case .url(let url) = source, !url.isFileURL {
            let raw = try validateURL(url.absoluteString)
            guard let resolved = URL(string: raw) else { throw NativeSurfaceError.importFailed("invalid media URL") }
            return resolved
        }
        if case .stream(let stream) = source { return stream.url }
        let file = source.locationURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw NativeSurfaceError.importFailed("no such file: \(file.path)")
        }
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw NativeSurfaceError.importFailed("not a file: \(file.path)")
        }
        guard let resolved = URL(string: percentEncodeFilePath(file.path)) else {
            throw NativeSurfaceError.importFailed("could not encode the local media path")
        }
        return resolved
    }
}
#endif
