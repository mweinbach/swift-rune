#if canImport(CRuneMedia) || (OggAudio && canImport(CRuneForeignAudio))
import Dispatch
import Foundation
#if canImport(CRuneMedia)
import CRuneMedia
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Keeps a downloaded, authenticated asset alive for the lifetime of its decoder.
final class DesktopMediaSource: Sendable {
    let url: URL
    private let temporaryDirectory: URL?
    let stream: MediaStream?
    #if os(Linux) && canImport(CRuneMedia)
    let streamHeaders: [UInt8]
    #endif

    static func validateHeaders(_ headers: [(name: String, value: String)]) throws {
        try MediaRequest.validateHeaders(headers)
    }

    convenience init(request: MediaRequest) throws {
        try self.init(request: request, downloadRemote: false)
    }

    convenience init(request: MediaRequest, downloadRemote: Bool) throws {
        try self.init(request: request, downloadRemote: downloadRemote, streamHTTP: false)
    }

    init(request: MediaRequest, downloadRemote: Bool, streamHTTP: Bool) throws {
        #if os(Linux) && canImport(CRuneMedia)
        try LinuxMediaSource.validate(request)
        let original = try LinuxMediaSource.resolve(request.source)
        if streamHTTP && !downloadRemote && !request.headers.isEmpty && Self.isHTTP(original) {
            // GStreamer copies the pairs before this Swift buffer is released.
            // A separate source-setup callback checks the origin for each URI.
            var bytes = [UInt8]()
            for (name, value) in request.headers {
                bytes.append(contentsOf: name.utf8)
                bytes.append(0)
                bytes.append(contentsOf: value.utf8)
                bytes.append(0)
            }
            streamHeaders = bytes
            url = original
            stream = nil
            temporaryDirectory = nil
            return
        }
        streamHeaders = []
        #elseif os(Windows) && canImport(CRuneMedia)
        try WindowsMediaSource.validate(request)
        let original = request.source.locationURL
        if request.source.isFile {
            guard FileManager.default.fileExists(atPath: original.path) else {
                throw NativeSurfaceError.importFailed("no such file: \(original.path)")
            }
            guard (try? original.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw NativeSurfaceError.importFailed("not a file: \(original.path)")
            }
        }
        #else
        try Self.validateHeaders(request.headers)
        let original = request.source.locationURL
        #endif
        if case .stream(let stream) = request.source {
            self.stream = stream
            url = stream.url
            temporaryDirectory = nil
            return
        }
        stream = nil
        guard !request.source.isFile, downloadRemote || !request.headers.isEmpty else {
            url = original
            temporaryDirectory = nil
            return
        }
        guard Self.isHTTP(original) else { throw DownloadError("Media request headers require HTTP or HTTPS") }

        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        #if os(Windows)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        #else
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        #endif
        var destination = directory.appendingPathComponent("media")
        let ext = original.pathExtension
        if !ext.isEmpty, ext.count <= 16, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            destination.appendPathExtension(ext)
        }
        do {
            try Self.download(original, headers: request.headers, to: destination)
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
        url = destination
        temporaryDirectory = directory
    }

    deinit {
        if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
    }

    private struct DownloadError: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    private static func isHTTP(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased()) && url.host != nil
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased() && port(lhs) == port(rhs)
    }

    private static func download(_ original: URL, headers: [(name: String, value: String)], to file: URL) throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: RedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var url = original
        var allowHeaders = true
        for _ in 0...10 {
            var request = URLRequest(url: url)
            if allowHeaders {
                for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            }
            let exchange = Exchange()
            let task = session.downloadTask(with: request) { location, response, error in
                exchange.finish(location: location, response: response, error: error, destination: file)
            }
            task.resume()
            let response = try exchange.wait()
            switch response.statusCode {
            case 200...299: return
            case 301, 302, 303, 307, 308:
                guard let location = response.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: url)?.absoluteURL, isHTTP(next) else {
                    throw DownloadError("Invalid HTTP media redirect")
                }
                allowHeaders = allowHeaders && sameOrigin(url, next)
                url = next
            default:
                throw DownloadError("Media server returned HTTP \(response.statusCode)")
            }
        }
        throw DownloadError("Too many HTTP media redirects")
    }

    /// Rebuild each redirected request explicitly so custom headers stay on their original origin.
    private final class RedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// One producer on URLSession's private queue publishes the result to the synchronous decoder.
    private final class Exchange: @unchecked Sendable {
        private let finished = DispatchSemaphore(value: 0)
        private var result: Result<HTTPURLResponse, any Error> = .failure(DownloadError("Missing HTTP media response"))

        func finish(location: URL?, response: URLResponse?, error: (any Error)?, destination: URL) {
            defer { finished.signal() }
            do {
                if let error { throw DownloadError("Media download failed (\((error as NSError).code))") }
                guard let response = response as? HTTPURLResponse else { throw DownloadError("Missing HTTP media response") }
                if (200...299).contains(response.statusCode) {
                    guard let location else { throw DownloadError("Missing downloaded media file") }
                    try FileManager.default.moveItem(at: location, to: destination)
                }
                result = .success(response)
            } catch {
                result = .failure(error)
            }
        }

        func wait() throws -> HTTPURLResponse {
            finished.wait()
            return try result.get()
        }
    }
}
#endif

#if canImport(CRuneMedia)
extension DesktopMediaSource {
    /// Each playbin or Media Foundation byte stream retains its provider
    /// until native callbacks have quiesced, including asynchronous teardown.
    func withByteSource<T>(_ body: (UnsafePointer<RuneMediaByteSource>?) throws -> T) rethrows -> T {
        guard let stream else { return try body(nil) }
        var native = RuneMediaByteSource(
            context: Unmanaged.passUnretained(stream).toOpaque(),
            length: stream.length,
            retain: { context in
                if let context { _ = Unmanaged<MediaStream>.fromOpaque(context).retain() }
            },
            release: { context in
                if let context { Unmanaged<MediaStream>.fromOpaque(context).release() }
            },
            read_at: { context, offset, bytes, count in
                guard let context, let bytes, count > 0 else { return -1 }
                let source = Unmanaged<MediaStream>.fromOpaque(context).takeUnretainedValue()
                do {
                    return try Int64(source.read(at: offset, into: UnsafeMutableRawBufferPointer(start: bytes, count: count)))
                } catch { return -1 }
            })
        return try withExtendedLifetime(stream) { try body(&native) }
    }
}
#endif
