#if canImport(CRuneMedia)
import Foundation

/// Validate the target before invoking either the filesystem or a Media
/// Foundation scheme handler. File and provider targets are resolved as byte
/// streams, with the extension used only to select a container parser.
internal struct WindowsMediaSource: Equatable {
    var location: String
    var container: String

    init(_ source: MediaSource) throws {
        switch source {
        case .file(let url) where url.isFileURL, .url(let url) where url.isFileURL:
            location = try Self.parseFileURL(url.absoluteString)
            container = try Self.validateLocalPath(location, absolute: true)
        case .file: throw NativeSurfaceError.importFailed("unsupported local media path")
        case .url(let url):
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = url.host, !host.isEmpty else {
                throw NativeSurfaceError.importFailed("unsupported media URL")
            }
            location = url.absoluteString
            container = ""
        case .stream(let stream):
            guard !stream.ext.isEmpty else {
                throw NativeSurfaceError.importFailed("in-memory media has no container extension")
            }
            guard stream.ext.utf8.count <= 16,
                  stream.ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                throw NativeSurfaceError.importFailed("invalid media stream container extension")
            }
            container = stream.ext.lowercased()
            location = stream.url.absoluteString
        }
    }

    static func validate(_ request: MediaRequest) throws {
        try DesktopMediaSource.validateHeaders(request.headers)
        _ = try Self(request.source)
    }

    static func parseFileURL(_ raw: String) throws -> String {
        let invalid = NativeSurfaceError.importFailed("unsupported file URL")
        guard raw.prefix(7).lowercased() == "file://" else { throw invalid }
        var path = raw.dropFirst(7)
        if path.first == "/" {
            path = path.dropFirst()
        } else if path.prefix(10).lowercased() == "localhost/" {
            path = path.dropFirst(10)
        } else {
            throw NativeSurfaceError.importFailed("remote file URL isn't supported")
        }
        guard !path.contains("?"), !path.contains("#"), let decoded = path.removingPercentEncoding,
              !decoded.isEmpty, decoded.first != "/", decoded.first != "\\" else { throw invalid }
        return decoded.replacingOccurrences(of: "/", with: "\\")
    }

    private static func isReserved(_ component: Substring) -> Bool {
        var stem = component.prefix { $0 != "." }
        while stem.last == " " { stem = stem.dropLast() }
        let name = stem.uppercased()
        switch name {
        case "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "CLOCK$": return true
        default:
            return name.count == 4 && (name.hasPrefix("COM") || name.hasPrefix("LPT"))
                && name.last.map { "123456789¹²³".contains($0) } == true
        }
    }

    /// Refuse drive-relative paths, alternate data streams, remote shares,
    /// device aliases, shortcuts, redirectors and playlists.
    static func validateLocalPath(_ path: String, absolute: Bool = false) throws -> String {
        let invalid = NativeSurfaceError.importFailed("local media must be a plain local file path")
        let raw = path.replacingOccurrences(of: "/", with: "\\")
        guard !raw.isEmpty, !raw.contains("?"), !raw.contains("*"), !raw.hasSuffix("\\"),
              !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !raw.drop(while: { $0.isWhitespace }).hasPrefix("\\\\") else { throw invalid }
        let prefix = Array(raw.utf8.prefix(3))
        let drive = prefix.count == 3 && prefix[1] == 58 && prefix[2] == 92 &&
            ((65...90).contains(prefix[0]) || (97...122).contains(prefix[0]))
        if absolute && !drive { throw invalid }
        let relative = raw.dropFirst(drive ? 3 : 0)
        guard !relative.contains(":") else { throw invalid }
        let components = relative.split(separator: "\\")
        for part in components where part != "." && part != ".." {
            guard part.last != ".", part.last != " ", !isReserved(part) else { throw invalid }
        }
        guard let name = components.last, let dot = name.lastIndex(of: ".") else {
            throw NativeSurfaceError.importFailed("unsupported local media file type")
        }
        let ext = name[name.index(after: dot)...].lowercased()
        switch ext {
        case "mp4", "m4v", "mp4v", "mov", "webm", "mkv", "mk3d", "avi", "wmv",
             "mpg", "mpeg", "mp2v", "m2t", "m2ts", "mts", "ts", "tts", "vob", "mod", "tod",
             "3gp", "3g2", "3gp2", "3gpp", "uvu", "ogv",
             "mp3", "mpa", "m4a", "aac", "adt", "adts", "ac3", "ec3", "amr",
             "wav", "aif", "aiff", "flac", "ogg", "oga", "opus", "mka", "weba", "wma":
            return ext
        default:
            throw NativeSurfaceError.importFailed("unsupported local media file type")
        }
    }
}
#endif
