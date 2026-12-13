// crates/procwatch/src/os_version.rs
import Foundation
#if os(Windows) || os(Android)
import CRuneProcwatch
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The product version reported by the platform. Keep its spelling (including
/// leading zeroes or a release suffix) independently of the numeric components.
public final class OSVersion: Equatable, CustomStringConvertible, Sendable {
    public let name: String
    public let version: String
    public let major: UInt32?
    public let minor: UInt32?
    public let patch: UInt32?
    /// The Windows build number, independent of a Unix-style patch version.
    public let build: UInt32?

    private init(name: String, version: String, major: UInt32?, minor: UInt32?,
                 patch: UInt32?, build: UInt32?) {
        self.name = name
        self.version = version
        self.major = major
        self.minor = minor
        self.patch = patch
        self.build = build
    }

    public static func == (lhs: OSVersion, rhs: OSVersion) -> Bool {
        lhs === rhs || (lhs.name.utf8.elementsEqual(rhs.name.utf8) &&
            lhs.version.utf8.elementsEqual(rhs.version.utf8) && lhs.major == rhs.major &&
            lhs.minor == rhs.minor && lhs.patch == rhs.patch && lhs.build == rhs.build)
    }

    public var description: String {
        if name.isEmpty { return version }
        if version.isEmpty || Self.containsVersionToken(name, version) { return name }
        return "\(name) \(version)"
    }

    // PRETTY_NAME can already include VERSION_ID, e.g. "Ubuntu 24.04.1 LTS".
    // A digit embedded in a product name, as in "OS2", isn't a version token.
    private static func containsVersionToken(_ text: String, _ version: String) -> Bool {
        func alphanumeric(_ b: UInt8) -> Bool {
            (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
        }
        let bytes = text.utf8, needle = version.utf8
        for i in bytes.indices where bytes[i] == needle.first {
            if i != bytes.startIndex && alphanumeric(bytes[bytes.index(before: i)]) { continue }
            guard bytes[i...].starts(with: needle) else { continue }
            let j = bytes.index(i, offsetBy: needle.count)
            if j == bytes.endIndex || !alphanumeric(bytes[j]) { return true }
        }
        return false
    }

    static func dotted(_ raw: String) -> (UInt32?, UInt32?, UInt32?) {
        var values = [UInt32?](repeating: nil, count: 3)
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8
            .split(separator: 46, maxSplits: 3, omittingEmptySubsequences: false)
        for (index, part) in parts.prefix(3).enumerated() {
            let digits = part.prefix { (48...57).contains($0) }
            guard let value = UInt32(String(decoding: digits, as: UTF8.self)) else { break }
            values[index] = value
            if digits.count < part.count { break }
        }
        return (values[0], values[1], values[2])
    }

    static func unix(name: String, release: String) -> OSVersion? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = release.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty || !version.isEmpty else { return nil }
        let (major, minor, patch) = dotted(version)
        return OSVersion(name: name, version: version, major: major, minor: minor, patch: patch, build: nil)
    }

    static func product(_ name: String, version: String) -> OSVersion? {
        let value = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : unix(name: name, release: value)
    }

    static func windows(major: UInt32, minor: UInt32, build: UInt32) -> OSVersion {
        OSVersion(name: "Windows", version: "\(major).\(minor).\(build)", major: major,
                  minor: minor, patch: nil, build: build)
    }

    static func osRelease(_ contents: String) -> OSVersion? {
        var name: String?, version: String?, pretty: String?
        for line in contents.split(whereSeparator: \.isNewline) {
            guard let split = line.firstIndex(of: "=") else { continue }
            let raw = line[line.index(after: split)...]
            switch line[..<split].trimmingCharacters(in: .whitespaces) {
            case "NAME": name = unquote(raw)
            case "VERSION_ID": version = unquote(raw)
            case "PRETTY_NAME": pretty = unquote(raw)
            default: continue
            }
        }
        if let version { return unix(name: name ?? pretty ?? "Linux", release: version) }
        return unix(name: pretty ?? name ?? "", release: "")
    }

    private static func unquote(_ value: Substring) -> String? {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        let quoted = text.count >= 2 && text.first == text.last
        let literal = quoted && text.first == "'"
        let double = quoted && text.first == "\""
        if double || literal { text = text.dropFirst().dropLast() }
        var output = ""
        var escaped = false
        for c in text {
            if escaped {
                if double && c != "\"" && c != "\\" && c != "$" && c != "\u{60}" { output.append("\\") }
                output.append(c)
                escaped = false
            } else if !literal && c == "\\" {
                escaped = true
            } else {
                output.append(c)
            }
        }
        if escaped { output.append("\\") }
        output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return output.isEmpty ? nil : output
    }

    fileprivate static let current: OSVersion? = query()

    private static func query() -> OSVersion? {
        #if arch(wasm32) || os(WASI)
        return nil
        #elseif os(Windows)
        var major: UInt32 = 0, minor: UInt32 = 0, build: UInt32 = 0
        guard rune_procwatch_windows_version(&major, &minor, &build) else { return nil }
        return windows(major: major, minor: minor, build: build)
        #elseif os(Android)
        var bytes = [CChar](repeating: 0, count: 256)
        let count = bytes.withUnsafeMutableBufferPointer {
            rune_procwatch_android_release($0.baseAddress, $0.count)
        }
        guard count > 0 else { return nil }
        return product("Android", version: String(decoding: bytes.prefix(count).map(UInt8.init(bitPattern:)), as: UTF8.self))
        #elseif canImport(Darwin)
        #if os(macOS)
        let name = "macOS"
        #elseif os(iOS)
        let name = "iOS"
        #elseif os(tvOS)
        let name = "tvOS"
        #elseif os(watchOS)
        let name = "watchOS"
        #elseif os(visionOS)
        let name = "visionOS"
        #else
        let name = "Darwin"
        #endif
        var length = 1024
        var bytes = [UInt8](repeating: 0, count: length)
        let ret = bytes.withUnsafeMutableBytes {
            sysctlbyname("kern.osproductversion", $0.baseAddress, &length, nil, 0)
        }
        guard ret == 0, let version = String(validating: bytes.prefix(length).prefix { $0 != 0 }, as: UTF8.self) else {
            return nil
        }
        return product(name, version: version)
        #elseif canImport(Glibc) || canImport(Musl)
        #if os(Linux)
        for path in ["/etc/os-release", "/usr/lib/os-release"] {
            guard let file = fopen(path, "r") else { continue }
            defer { fclose(file) }
            var bytes = [UInt8](repeating: 0, count: 16 * 1024)
            let count = bytes.withUnsafeMutableBytes { fread($0.baseAddress, 1, $0.count, file) }
            if ferror(file) == 0, let os = osRelease(String(decoding: bytes.prefix(count), as: UTF8.self)) { return os }
        }
        #endif
        var info = utsname()
        guard uname(&info) == 0 else { return nil }
        func text<T>(_ value: inout T) -> String {
            withUnsafeBytes(of: &value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return unix(name: text(&info.sysname), release: text(&info.release))
        #else
        return nil
        #endif
    }
}

/// Rust's OsVersion spelling is also available to callers of the Swift port.
public typealias OsVersion = OSVersion

/// A process-wide, immutable snapshot. Failed probes are cached as well.
public func osVersion() -> OSVersion? { OSVersion.current }

extension Procwatch {
    /// Product version and native build data, cached for the process lifetime.
    public static func osVersion() -> OSVersion? { OSVersion.current }
}

extension RunePerf {
    public static func osVersion() -> OSVersion? { OSVersion.current }
}
