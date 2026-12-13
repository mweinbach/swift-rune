import Foundation

extension LinuxNotificationFormat {
    /// A freedesktop icon name is a theme key. Reject filenames, paths,
    /// URI schemes, control characters and ambiguous traversal-like keys.
    public static func isValidThemedIconName(_ name: String) -> Bool {
        func alphaNumeric(_ c: UInt8) -> Bool {
            (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c)
        }
        guard let first = name.utf8.first, alphaNumeric(first), name.utf8.count <= 255,
              !name.hasSuffix("."), !name.contains(".."),
              name.utf8.allSatisfy({ alphaNumeric($0) || [45, 95, 46, 43].contains($0) }) else { return false }
        let suffixes = [".png", ".jpg", ".jpeg", ".svg", ".svgz", ".xpm", ".ico", ".icns",
                        ".bmp", ".webp", ".gif", ".exe"]
        let lower = name.lowercased()
        return !suffixes.contains(where: lower.hasSuffix)
    }

    private static func safeAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && (2...4096).contains(path.utf8.count) &&
        !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) &&
        !path.contains("\\") && !path.split(separator: "/").contains("..")
    }

    private static func safeEscapes(_ path: String) -> Bool {
        func nibble(_ byte: UInt8?) -> UInt8? {
            guard let byte else { return nil }
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: return nil
            }
        }
        var bytes = path.utf8.makeIterator()
        while let byte = bytes.next() {
            guard byte == 37 else { continue }
            guard let hi = nibble(bytes.next()), let lo = nibble(bytes.next()) else { return false }
            let decoded = (hi << 4) | lo
            if decoded < 32 || [127, 46, 47, 92].contains(decoded) { return false }
        }
        return true
    }

    /// An explicit theme preference always wins. Missing or invalid icons
    /// produce an empty app_icon, leaving selection to the notification daemon.
    public static func fdoAppIcon(
        iconName: String?, iconPath: String?,
        pathExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> String {
        if let iconName { return isValidThemedIconName(iconName) ? iconName : "" }
        guard let raw = iconPath else { return "" }
        if isValidThemedIconName(raw) { return raw }
        if raw.hasPrefix("file://") {
            let path = String(raw.dropFirst(7))
            guard raw.utf8.count <= 4096, safeAbsolutePath(path), safeEscapes(path),
                  path.contains("%") || pathExists(path) else { return "" }
            return raw
        }
        return safeAbsolutePath(raw) && pathExists(raw) ? raw : ""
    }
}
