import Foundation

/// Images are validated by the receiving backend. A rejected image is
/// omitted from the notification without affecting its text or actions.
public enum NotificationImage: Sendable, Equatable, Hashable {
    case path(String)
    case encoded(mime: String, bytes: [UInt8])
    case rgba(width: Int, height: Int, pixels: [UInt8])

    public static let maxBytes = 8 * 1024 * 1024
    public static let maxDimension = 4096

    public static func png(_ bytes: [UInt8]) -> Self { .encoded(mime: "image/png", bytes: bytes) }
    public static func jpeg(_ bytes: [UInt8]) -> Self { .encoded(mime: "image/jpeg", bytes: bytes) }

    public static func path(_ url: URL) -> Self {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            return .path("")
        }
        return .path(url.path)
    }
}

extension RuneNotifyConstants {
    public static let maxImageBytes = NotificationImage.maxBytes
    public static let maxImageDimension = NotificationImage.maxDimension
}

internal enum NotificationImageFormat: String, Sendable {
    case png, jpeg, gif, webp

    init?(mime: String) {
        let trimmed = mime.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 10,
              trimmed.utf8.allSatisfy({ $0 < 128 }),
              trimmed.prefix(6).lowercased() == "image/" else { return nil }
        self.init(fileExtension: String(trimmed.dropFirst(6)))
    }

    init?(fileExtension: String) {
        guard fileExtension.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let ext = fileExtension.lowercased()
        self.init(rawValue: ext == "jpg" ? "jpeg" : ext)
    }

    var mime: String { "image/" + rawValue }
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }

    private static func isDrivePath(_ path: String) -> Bool {
        var it = path.utf8.makeIterator()
        guard let lead = it.next(), (65...90).contains(lead) || (97...122).contains(lead),
              it.next() == 58, let slash = it.next() else { return false }
        return slash == 47 || slash == 92
    }

    /// Syntax-only validation is shared by all payload builders. Existence
    /// and size are checked when the local backend actually opens a file.
    static func localPath(_ path: String) -> Self? {
        guard !path.isEmpty, path.utf8.count <= 4096,
              !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              !path.contains("://"), !path.hasPrefix("\\\\"), !path.hasPrefix("//") else { return nil }
        let windows = isDrivePath(path)
        guard windows || path.hasPrefix("/") else { return nil }
        let suffix = path.dropFirst(windows ? 2 : 0)
        guard !suffix.contains(":") else { return nil }
        let parts = suffix.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" })
        guard !parts.contains(".."), let name = parts.last, let dot = name.lastIndex(of: ".") else { return nil }
        return Self(fileExtension: String(name[name.index(after: dot)...]))
    }

    static func fileURI(_ path: String) -> String? {
        guard localPath(path) != nil else { return nil }
        let windows = isDrivePath(path)
        let hex = Array("0123456789ABCDEF".utf8)
        var out = Array("file://".utf8)
        if windows { out.append(47); out.append(contentsOf: path.utf8.prefix(2)) }
        for b in path.utf8.dropFirst(windows ? 2 : 0) {
            switch b {
            case 47, 92: out.append(47)
            case 65...90, 97...122, 48...57, 45, 95, 46, 126: out.append(b)
            default: out.append(37); out.append(hex[Int(b >> 4)]); out.append(hex[Int(b & 15)])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    func dimensions(of b: [UInt8]) -> (width: Int, height: Int)? {
        func be16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        func le16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func le24(_ i: Int) -> Int { le16(i) | Int(b[i + 2]) << 16 }
        switch self {
        case .png:
            guard b.count >= 24, b.starts(with: [137,80,78,71,13,10,26,10, 0,0,0,13, 73,72,68,82]),
                  be16(16) == 0, be16(20) == 0 else { return nil }
            return (be16(18), be16(22))
        case .gif:
            guard b.count >= 10, b.starts(with: "GIF87a".utf8) || b.starts(with: "GIF89a".utf8) else { return nil }
            return (le16(6), le16(8))
        case .jpeg:
            guard b.count >= 4, b.starts(with: [0xff, 0xd8]) else { return nil }
            var i = 2
            while i < b.count {
                guard b[i] == 0xff else { return nil }
                while i < b.count, b[i] == 0xff { i += 1 }
                guard i < b.count else { return nil }
                let marker = b[i]
                i += 1
                switch marker {
                case 0, 1, 0xd0...0xd8: continue
                case 0xd9, 0xda: return nil
                default: break
                }
                guard i + 2 <= b.count else { return nil }
                let size = be16(i)
                guard size >= 2, size <= b.count - i else { return nil }
                switch marker {
                case 0xc0...0xc3, 0xc5...0xc7, 0xc9...0xcb, 0xcd...0xcf:
                    guard size >= 7 else { return nil }
                    return (be16(i + 5), be16(i + 3))
                default: i += size
                }
            }
            return nil
        case .webp:
            guard b.count >= 16, b.starts(with: "RIFF".utf8),
                  b[8..<12].elementsEqual("WEBP".utf8) else { return nil }
            switch String(decoding: b[12..<16], as: UTF8.self) {
            case "VP8X":
                guard b.count >= 30, le16(16) >= 10 || le16(18) != 0 else { return nil }
                return (le24(24) + 1, le24(27) + 1)
            case "VP8L":
                guard b.count >= 25, b[20] == 0x2f else { return nil }
                return ((le16(21) & 0x3fff) + 1, ((le24(22) >> 6) & 0x3fff) + 1)
            case "VP8 ":
                guard b.count >= 30, b[20] & 1 == 0,
                      b[23..<26].elementsEqual([0x9d, 1, 0x2a]) else { return nil }
                return (le16(26) & 0x3fff, le16(28) & 0x3fff)
            default: return nil
            }
        }
    }

    func acceptsDimensions(of bytes: [UInt8]) -> Bool {
        guard let (w,h) = dimensions(of: bytes) else { return false }
        let range = 1...NotificationImage.maxDimension
        return range.contains(w) && range.contains(h)
    }
}
