import Foundation
import RuneRef

public struct PreviewError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    public var description: String
    public var errorDescription: String? { description }
    public init(_ message: String) { description = message }

    /// Keep interpolation and filesystem diagnostics off the normal read and
    /// validation paths. The public initializer remains usable as a function.
    @inline(never)
    static func diagnostic(_ message: @autoclosure () -> String) -> Self {
        PreviewError(message())
    }
}

public enum PreviewLimits {
    public static let schemaVersion: UInt32 = 1
    public static let formatID = "rune.story.preview.bundle"
    public static let jspiMinBrowsers = "Chrome/Edge 137+, Firefox 153+, Safari/iOS 27+"
    public static let maxManifestBytes = 2 * 1024 * 1024
    public static let maxViewports = 16
    public static let maxAssets = 256
    public static let maxActions = 512
    public static let maxSampleChanges = 12
    public static let maxNotes = 64
    public static let maxRecommendedHeaders = 32
    public static let maxSingleAssetBytes: UInt64 = 64 * 1024 * 1024
    public static let maxTotalBundleBytes: UInt64 = 128 * 1024 * 1024
    public static let maxTextFieldBytes = 4096
    public static let maxAssetFilenameBytes = 128
    public static let maxAssetPathBytes = 256
    public static let maxAssetDepth = 12
    public static let recommendedInteractiveWarnBytes: UInt64 = 2 * 1024 * 1024
    static let hashPrefixLength = 16
}

extension UInt8 {
    var asciiLower: UInt8 { (65...90).contains(self) ? self + 32 : self }
    var asciiAlpha: Bool { (97...122).contains(asciiLower) }
    var asciiDigit: Bool { (48...57).contains(self) }
    var asciiHex: Bool { asciiDigit || (97...102).contains(asciiLower) }
    var asciiAlphanumeric: Bool { asciiAlpha || asciiDigit }
    var asciiSpace: Bool { self == 32 || self == 9 || self == 10 || self == 12 || self == 13 }
}

public func contentHash(_ bytes: [UInt8]) -> String { Blake3.hashHex(bytes) }

public func isValidBlake3Hex(_ digest: String) -> Bool {
    digest.utf8.count == 64 && digest.utf8.allSatisfy { $0.asciiDigit || (97...102).contains($0) }
}

public func sanitizeSlug(_ raw: String) -> String {
    var bytes: [UInt8] = []
    var lastDash = true
    for b in raw.utf8 {
        if bytes.count >= 48 { break }
        if b.asciiAlphanumeric {
            bytes.append(b.asciiLower)
            lastDash = false
        } else if !lastDash {
            bytes.append(45)
            lastDash = true
        }
    }
    if bytes.last == 45 { bytes.removeLast() }
    let slug = String(decoding: bytes, as: UTF8.self)
    return slug.isEmpty || isWindowsReservedDeviceName(slug) ? "item" : slug
}

func sanitizeExt(_ raw: String) -> String {
    String(decoding: raw.utf8.lazy.filter(\.asciiAlphanumeric).prefix(12).map(\.asciiLower), as: UTF8.self)
}

public func isWindowsReservedDeviceName(_ segment: String) -> Bool {
    let stem = segment.prefix(while: { $0 != "." }).lowercased()
    if ["con", "prn", "aux", "nul"].contains(stem) { return true }
    guard stem.utf8.count == 4, let last = stem.utf8.last, (49...57).contains(last) else { return false }
    return stem.hasPrefix("com") || stem.hasPrefix("lpt")
}

public func isSafePathSegment(_ segment: String, allowUpper: Bool = true) -> Bool {
    !segment.isEmpty && segment.utf8.count <= PreviewLimits.maxAssetFilenameBytes &&
        !segment.hasPrefix(".") && !segment.hasSuffix(".") && !segment.contains("..") &&
        !isWindowsReservedDeviceName(segment) &&
        segment.utf8.allSatisfy {
            $0.asciiDigit || (97...122).contains($0) || (allowUpper && (65...90).contains($0))
                || $0 == 45 || $0 == 95 || $0 == 46
        }
}

private func safeSegments(_ path: String, maxSegments: Int, allowUpperFirst: Bool) -> Bool {
    guard !path.isEmpty, path.utf8.count <= PreviewLimits.maxAssetPathBytes else { return false }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    return parts.count <= maxSegments && parts.enumerated().allSatisfy { index, segment in
        isSafePathSegment(String(segment), allowUpper: allowUpperFirst || index > 0)
    }
}

public func isSafeRelativeSubpath(_ path: String, maxSegments: Int = PreviewLimits.maxAssetDepth) -> Bool {
    safeSegments(path, maxSegments: maxSegments, allowUpperFirst: true)
}

public func isSafeRelativeAssetPath(_ path: String) -> Bool {
    guard path.hasPrefix("assets/"), path.utf8.count <= PreviewLimits.maxAssetPathBytes else { return false }
    return safeSegments(String(path.dropFirst(7)), maxSegments: PreviewLimits.maxAssetDepth, allowUpperFirst: false)
}

func hexPrefix(_ digest: String) -> String {
    let length = PreviewLimits.hashPrefixLength
    var prefix = String()
    prefix.reserveCapacity(length)
    for byte in digest.utf8 where byte.asciiHex {
        prefix.unicodeScalars.append(Unicode.Scalar(byte.asciiLower))
        if prefix.utf8.count == length { return prefix }
    }
    while prefix.utf8.count < length { prefix.append("0") }
    return prefix
}

public func hashedAssetRelativePath(digest: String, slug: String, ext: String) -> String {
    let suffix = sanitizeExt(ext)
    let prefix = hexPrefix(digest), name = sanitizeSlug(slug)
    var path = String()
    path.reserveCapacity(8 + prefix.utf8.count + name.utf8.count + (suffix.isEmpty ? 0 : suffix.utf8.count + 1))
    path.append("assets/")
    path.append(prefix)
    path.append("-")
    path.append(name)
    if !suffix.isEmpty {
        path.append(".")
        path.append(suffix)
    }
    return path
}
