import Foundation

/// RFC 2483 local file URIs shared by paste, drag and drop, and application
/// launch. The byte API preserves Unix paths that are not UTF-8.
public enum ClipboardURIList {
    private static let hex = Array("0123456789ABCDEF".utf8)
    private static let prefix = Array("file://".utf8)

    public static func encode(_ paths: [String]) -> Data {
        encode(rawPaths: paths.map { Array($0.utf8) })
    }

    public static func encode(files: [URL]) -> Data {
        let paths = files.compactMap { file -> [UInt8]? in
            guard file.isFileURL else { return nil }
            // Use the escaped spelling. Swift's URL.path replaces invalid
            // UTF-8, which could silently target a different file.
            return filePathBytes(Array(file.absoluteURL.absoluteString.utf8)[...])
        }
        return encode(rawPaths: paths)
    }

    public static func encode(rawPaths: [[UInt8]]) -> Data {
        var output = Data()
        for raw in rawPaths {
            guard let path = absolutePath(raw), !path.contains(0) else { continue }
            output.append(contentsOf: prefix)
            appendPath(path, to: &output)
            output.append(contentsOf: [13, 10])
        }
        return output
    }

    /// Returns the underlying bytes rather than substituting a replacement
    /// character for a path containing invalid UTF-8.
    public static func parseBytes(_ bytes: Data) -> [[UInt8]] {
        var input = Array(bytes)[...]
        while input.last == 0 { input = input.dropLast() }
        return input.split(separator: 10).compactMap { raw in
            var line = raw
            while let first = line.first, isWhitespace(first) { line = line.dropFirst() }
            while let last = line.last, isWhitespace(last) { line = line.dropLast() }
            guard !line.isEmpty, line.first != 35 else { return nil }
            return filePathBytes(line)
        }
    }

    public static func parse(_ bytes: Data) -> [String] {
        parseBytes(bytes).compactMap { String(bytes: $0, encoding: .utf8) }
    }

    public static func parseFileURLs(_ bytes: Data) -> [URL] {
        parseBytes(bytes).compactMap(fileURL)
    }

    public static func fileURL(from uri: String) -> URL? {
        filePathBytes(Array(uri.utf8)[...]).flatMap(fileURL)
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9 || byte == 10 || byte == 12 || byte == 13
    }

    private static func absolutePath(_ bytes: [UInt8]) -> [UInt8]? {
        #if os(Windows)
        var path = bytes.map { $0 == 92 ? UInt8(47) : $0 }
        if path.starts(with: [47, 47]) { return nil }
        if path.count >= 3, isAlpha(path[0]), path[1] == 58, path[2] == 47 { path.insert(47, at: 0) }
        return path.first == 47 && String(bytes: path, encoding: .utf8) != nil ? path : nil
        #else
        return bytes.first == 47 ? bytes : nil
        #endif
    }

    private static func appendPath(_ path: [UInt8], to output: inout Data) {
        for byte in path {
            if isAlpha(byte) || (48...57).contains(byte) || byte == 45 || byte == 46 || byte == 47
                || byte == 58 || byte == 95 || byte == 126 {
                output.append(byte)
            } else {
                output.append(37)
                output.append(hex[Int(byte >> 4)])
                output.append(hex[Int(byte & 15)])
            }
        }
    }

    private static func fileURL(_ path: [UInt8]) -> URL? {
        guard let absolute = absolutePath(path) else { return nil }
        var data = Data(prefix)
        appendPath(absolute, to: &data)
        return URL(string: String(decoding: data, as: UTF8.self))
    }

    private static func isAlpha(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func digit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 65 + 10
        case 97...102: return byte - 97 + 10
        default: return nil
        }
    }

    private static func filePathBytes(_ uri: ArraySlice<UInt8>) -> [UInt8]? {
        guard uri.count >= 8, uri.prefix(7).elementsEqual(prefix, by: {
            ($0 >= 65 && $0 <= 90 ? $0 + 32 : $0) == $1
        }) else { return nil }
        let rest = uri.dropFirst(7)
        guard let slash = rest.firstIndex(of: 47) else { return nil }
        let host = rest[..<slash]
        guard host.isEmpty || String(bytes: host, encoding: .ascii)?.lowercased() == "localhost" else { return nil }
        let raw = rest[slash...].prefix { $0 != 63 && $0 != 35 }
        var path: [UInt8] = []
        path.reserveCapacity(raw.count)
        var input = raw.makeIterator()
        while let byte = input.next() {
            if byte == 37 {
                guard let high = input.next().flatMap(digit), let low = input.next().flatMap(digit) else { return nil }
                path.append((high << 4) | low)
            } else {
                path.append(byte)
            }
        }
        guard path.first == 47, !path.contains(0) else { return nil }
        #if os(Windows)
        guard !path.starts(with: [47, 47]), !path.starts(with: [47, 92]),
              String(bytes: path, encoding: .utf8) != nil else { return nil }
        if path.count >= 3, isAlpha(path[1]), path[2] == 58, path.count == 3 || path[3] == 47 {
            path.removeFirst()
        }
        #endif
        return path
    }
}

public extension ClipboardURIList {
    static let maxURLBytes = 16_384
    static let maxURLTitleBytes = 1024

    /// Preserve the original scheme and escaped spelling. A local file belongs
    /// to the file list and must never become a URL offered to an application.
    static func sanitizeURL(_ raw: String) -> String? {
        guard !raw.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        var bytes = raw.utf8[...]
        while bytes.first == 32 { bytes = bytes.dropFirst() }
        while bytes.last == 32 { bytes = bytes.dropLast() }
        guard (1...maxURLBytes).contains(bytes.count), let colon = bytes.firstIndex(of: 58) else { return nil }
        let scheme = bytes[..<colon]
        let body = bytes[bytes.index(after: colon)...]
        func alpha(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
        guard scheme.count >= 2, !body.isEmpty, let first = scheme.first, alpha(first),
              scheme.allSatisfy({ alpha($0) || (48...57).contains($0) || $0 == 43 || $0 == 45 || $0 == 46 }),
              !["file", "javascript", "vbscript"].contains(String(decoding: scheme, as: UTF8.self).lowercased()) else {
            return nil
        }
        if body.starts(with: [47, 47]), body.count == 2 || body.starts(with: [47, 47, 47]) { return nil }
        let clean = String(decoding: bytes, as: UTF8.self)
        return clean.unicodeScalars.contains(where: { $0.properties.isWhitespace }) ? nil : clean
    }

    static func sanitizeURLTitle(_ raw: String) -> String? {
        var output = String.UnicodeScalarView()
        var previousSpace = true, count = 0
        for scalar in raw.unicodeScalars {
            let next: Unicode.Scalar
            switch scalar.value {
            case 9, 10, 13: next = " "
            default:
                if scalar.properties.generalCategory == .control { continue }
                next = scalar
            }
            if next == " " && previousSpace { continue }
            count += next.utf8.count
            if count > maxURLTitleBytes { break }
            previousSpace = next == " "
            output.append(next)
        }
        while output.last?.properties.isWhitespace == true { output.removeLast() }
        return output.isEmpty ? nil : String(output)
    }

    static func percentEncodeNonASCII(_ url: String) -> String {
        guard !url.utf8.allSatisfy({ $0 < 128 }) else { return url }
        let hex = Array("0123456789ABCDEF".utf8)
        var output: [UInt8] = []
        for byte in url.utf8 {
            if byte < 128 { output.append(byte) }
            else { output += [37, hex[Int(byte >> 4)], hex[Int(byte & 15)]] }
        }
        return String(decoding: output, as: UTF8.self)
    }

    static func encodeURL(_ url: String) -> Data? {
        sanitizeURL(url).map { Data(($0 + "\r\n").utf8) }
    }

    static func parseFirstURL(_ bytes: Data) -> String? {
        var input = bytes[...]
        while input.last == 0 { input = input.dropLast() }
        for var line in input.split(separator: 10) {
            while let first = line.first, isWhitespace(first) { line = line.dropFirst() }
            while let last = line.last, isWhitespace(last) { line = line.dropLast() }
            if !line.isEmpty, line.first != 35, line.count <= maxURLBytes,
               let text = String(bytes: line, encoding: .utf8), let url = sanitizeURL(text) {
                return url
            }
        }
        return nil
    }
}
