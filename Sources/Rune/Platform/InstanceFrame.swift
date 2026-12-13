import Foundation
#if os(Windows)
import CRuneWin32
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// =============================================================================
// Byte-safe single-instance wire framing and launch payload
// (`open_url/instance/frame.rs`, upstream 239089f70)
// =============================================================================

/// A native operating-system string (`std::ffi::OsString`): raw bytes on Unix (so valid
/// non-UTF-8 filenames survive), UTF-16/WTF-16 code units on Windows (so unpaired surrogates
/// survive).
public struct OSString: Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    #if os(Windows)
    /// The raw UTF-16/WTF-16 code units.
    public var units: [UInt16]

    public init(units: [UInt16]) { self.units = units }
    public init(_ string: String) { units = Array(string.utf16) }

    /// The value as a `String` when it is valid UTF-16, else `nil`.
    public var string: String? { InstanceFrame.validUTF16(units) }
    /// The value as a `String`, replacing invalid sequences with U+FFFD.
    public var lossyString: String { String(decoding: units, as: UTF16.self) }
    /// `os_to_wire`: little-endian UTF-16 code units.
    public var wireBytes: [UInt8] { InstanceFrame.windowsWire(units) }
    /// `wire_to_os`: `nil` for an odd byte length.
    public init?(wireBytes: [UInt8]) {
        guard let units = InstanceFrame.windowsUnits(fromWire: wireBytes) else { return nil }
        self.units = units
    }
    #else
    /// The raw bytes (`OsStrExt::as_bytes`).
    public var bytes: [UInt8]

    public init(bytes: [UInt8]) { self.bytes = bytes }
    public init(_ string: String) { bytes = Array(string.utf8) }

    /// The value as a `String` when it is valid UTF-8, else `nil` (`OsStr::to_str`).
    public var string: String? { InstanceFrame.validUTF8(bytes) }
    /// The value as a `String`, replacing invalid sequences with U+FFFD (`to_string_lossy`).
    public var lossyString: String { String(decoding: bytes, as: UTF8.self) }
    /// `os_to_wire`: the raw bytes.
    public var wireBytes: [UInt8] { bytes }
    /// `wire_to_os`: always succeeds on Unix.
    public init?(wireBytes: [UInt8]) { bytes = wireBytes }
    #endif

    public init(stringLiteral value: String) { self.init(value) }
    public var description: String { lossyString }
}

/// Command-line arguments and working directory forwarded from a secondary launch by
/// `SingleInstance.claim` to `App.onOpenArgs` (`rune::LaunchArgs`).
///
/// `args` holds every argument after the executable name (`argv[1...]`) as raw `OSString`s,
/// preserving non-UTF-8 Unix filenames and arbitrary flags verbatim. `cwd` holds the secondary
/// process's working directory when available, so relative paths in `args` can be resolved against
/// the caller's directory rather than the primary process's.
public struct LaunchArgs: Hashable, Sendable {
    /// Raw command-line arguments after the executable name (`argv[1...]`).
    public var args: [OSString]
    /// The invoking process's working directory, when known.
    public var cwd: OSString?

    /// Builds a payload from raw arguments and an optional working directory (`LaunchArgs::new`).
    public init(args: [OSString], cwd: OSString?) {
        self.args = args
        self.cwd = cwd
    }

    /// Builds a payload from UTF-8 arguments and an optional working directory path.
    public init(arguments: [String], cwd: String?) {
        self.init(args: arguments.map { OSString($0) }, cwd: cwd.map { OSString($0) })
    }

    /// The arguments as strings, replacing invalid sequences with U+FFFD.
    public var arguments: [String] { args.map(\.lossyString) }
    /// The working directory as a path string, replacing invalid sequences with U+FFFD.
    public var cwdPath: String? { cwd?.lossyString }
    /// The working directory as a file URL.
    public var cwdURL: URL? { cwdPath.map { URL(fileURLWithPath: $0, isDirectory: true) } }
}

/// Protocol v3 framing for `SingleInstance` (`open_url/instance/frame.rs`).
///
/// ```text
/// MAGIC_V3 (16 bytes) | body_len: u32 LE | record*
/// record = tag: u8 | len: u32 LE | payload: [u8; len]
/// ```
///
/// Legacy v2 (`magicV2`, NUL-separated UTF-8) remains accepted on the receiving side.
public enum InstanceFrame {
    /// Legacy v2 message prefix: `u32` LE body length followed by NUL-separated UTF-8 strings.
    public static let magicV2: [UInt8] = Array("rune-instance 2\0".utf8)
    /// v3 message prefix: `u32` LE body length followed by length-prefixed TLV records.
    public static let magicV3: [UInt8] = Array("rune-instance 3\0".utf8)
    /// Shared byte length of `magicV2` and `magicV3`.
    public static let magicLen = 16
    /// Byte length of the v2/v3 header (magic plus little-endian `u32` body length).
    public static let headLen = magicLen + 4

    /// Legacy v2 argument prefix that carries a launch's deduplication id.
    public static let idArg = "--rune-launch-id="
    /// Legacy v2 argument prefix that carries a Linux launch's activation token.
    public static let tokenArg = "--rune-activation-token="

    static let tagID: UInt8 = 1
    static let tagToken: UInt8 = 2
    static let tagCwd: UInt8 = 3
    static let tagArg: UInt8 = 4

    /// Decoded v3 TLV records before platform `OSString` conversion.
    public struct RawFrame: Equatable, Sendable {
        public var id: String?
        public var token: String?
        public var cwd: [UInt8]?
        public var args: [[UInt8]]

        public init(id: String?, token: String?, cwd: [UInt8]?, args: [[UInt8]]) {
            self.id = id
            self.token = token
            self.cwd = cwd
            self.args = args
        }
    }

    /// Decoded single-instance launch message (from v3, v2, or Windows v1).
    public struct DecodedMessage: Equatable, Sendable {
        public var id: String?
        public var token: String?
        public var cwd: OSString?
        public var args: [OSString]

        public init(id: String?, token: String?, cwd: OSString?, args: [OSString]) {
            self.id = id
            self.token = token
            self.cwd = cwd
            self.args = args
        }
    }

    private static func pushRecord(_ body: inout [UInt8], tag: UInt8, payload: [UInt8]) {
        guard let len = UInt32(exactly: payload.count) else { return }
        body.append(tag)
        appendLE(&body, len)
        body.append(contentsOf: payload)
    }

    private static func appendLE(_ out: inout [UInt8], _ value: UInt32) {
        out.append(UInt8(truncatingIfNeeded: value))
        out.append(UInt8(truncatingIfNeeded: value >> 8))
        out.append(UInt8(truncatingIfNeeded: value >> 16))
        out.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    /// Reads a little-endian `u32` at `offset` (caller checks bounds).
    static func readLE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    /// Encodes raw byte records into a complete v3 wire message (`encode_v3_raw`).
    public static func encodeV3Raw(id: String, token: String?, cwd: [UInt8]?, args: [[UInt8]]) -> [UInt8] {
        var body: [UInt8] = []
        if !id.isEmpty {
            pushRecord(&body, tag: tagID, payload: Array(id.utf8))
        }
        if let token, !token.isEmpty {
            pushRecord(&body, tag: tagToken, payload: Array(token.utf8))
        }
        if let cwd, !cwd.isEmpty {
            pushRecord(&body, tag: tagCwd, payload: cwd)
        }
        for arg in args {
            pushRecord(&body, tag: tagArg, payload: arg)
        }
        var message: [UInt8] = []
        message.reserveCapacity(headLen + body.count)
        message.append(contentsOf: magicV3)
        appendLE(&message, UInt32(truncatingIfNeeded: body.count))
        message.append(contentsOf: body)
        return message
    }

    /// Decodes a v3 TLV body into raw byte records (`decode_v3_raw`); `nil` on truncation or invalid
    /// UTF-8 in metadata tags. Unknown tags with valid lengths are skipped for forward compatibility.
    public static func decodeV3Raw(_ body: [UInt8]) -> RawFrame? {
        var id: String?
        var token: String?
        var cwd: [UInt8]?
        var args: [[UInt8]] = []
        var i = 0
        while i < body.count {
            let tag = body[i]
            guard body.count - i >= 5, let len = Int(exactly: readLE(body, at: i + 1)) else { return nil }
            let start = i + 5
            let (end, overflow) = start.addingReportingOverflow(len)
            guard !overflow, end <= body.count else { return nil }
            let payload = Array(body[start..<end])
            switch tag {
            case tagID:
                guard let s = validUTF8(payload) else { return nil }
                if !s.isEmpty && id == nil { id = s }
            case tagToken:
                guard let s = validUTF8(payload) else { return nil }
                if !s.isEmpty && token == nil { token = s }
            case tagCwd:
                if !payload.isEmpty && cwd == nil { cwd = payload }
            case tagArg:
                args.append(payload)
            default:
                break
            }
            i = end
        }
        return RawFrame(id: id, token: token, cwd: cwd, args: args)
    }

    /// Encodes native OS launch arguments and working directory into a complete v3 wire message.
    public static func encodeV3(id: String, token: String?, cwd: OSString?, args: [OSString]) -> [UInt8] {
        encodeV3Raw(id: id, token: token, cwd: cwd?.wireBytes, args: args.map(\.wireBytes))
    }

    /// Decodes a v3 TLV body into native `OSString` arguments and optional working directory.
    public static func decodeV3(_ body: [UInt8]) -> DecodedMessage? {
        guard let raw = decodeV3Raw(body) else { return nil }
        var cwd: OSString?
        if let bytes = raw.cwd {
            guard let value = OSString(wireBytes: bytes) else { return nil }
            cwd = value
        }
        var args: [OSString] = []
        args.reserveCapacity(raw.args.count)
        for bytes in raw.args {
            guard let value = OSString(wireBytes: bytes) else { return nil }
            args.append(value)
        }
        return DecodedMessage(id: raw.id, token: raw.token, cwd: cwd, args: args)
    }

    /// Decodes a legacy v2 (or Windows v1) NUL-separated UTF-8 body (`decode_v2`).
    public static func decodeV2(_ body: [UInt8]) -> DecodedMessage? {
        guard let text = validUTF8(body) else { return nil }
        var id: String?
        var token: String?
        var args: [OSString] = []
        for part in text.split(separator: "\0", omittingEmptySubsequences: true) {
            if part.hasPrefix(idArg) {
                let rest = String(part.dropFirst(idArg.count))
                if !rest.isEmpty && id == nil { id = rest }
            } else if part.hasPrefix(tokenArg) {
                let rest = String(part.dropFirst(tokenArg.count))
                if !rest.isEmpty && token == nil { token = rest }
            } else {
                args.append(OSString(String(part)))
            }
        }
        return DecodedMessage(id: id, token: token, cwd: nil, args: args)
    }

    /// The protocol version a 16-byte header announces: 3, 2, or `nil` for anything else.
    public static func version(ofMagic magic: ArraySlice<UInt8>) -> Int? {
        if magic.elementsEqual(magicV3) { return 3 }
        if magic.elementsEqual(magicV2) { return 2 }
        return nil
    }

    /// Decodes a complete framed packet (v3 or v2 header + body), bounded by `maxBody`.
    public static func decode(packet: [UInt8], maxBody: Int = SingleInstance.maxMessageBytes) -> DecodedMessage? {
        guard packet.count >= headLen, let version = version(ofMagic: packet[0..<magicLen]) else { return nil }
        guard let len = Int(exactly: readLE(packet, at: magicLen)),
              len <= maxBody, len <= packet.count - headLen else { return nil }
        let body = Array(packet[headLen..<(headLen + len)])
        return version == 3 ? decodeV3(body) : decodeV2(body)
    }

    // MARK: Encoding helpers available on every host (so both platforms' rules are testable)

    /// Windows `os_to_wire`: little-endian UTF-16 code units.
    public static func windowsWire(_ units: [UInt16]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(units.count * 2)
        for unit in units {
            out.append(UInt8(truncatingIfNeeded: unit))
            out.append(UInt8(truncatingIfNeeded: unit >> 8))
        }
        return out
    }

    /// Windows `wire_to_os`: `nil` for an odd byte length (not valid UTF-16LE).
    public static func windowsUnits(fromWire bytes: [UInt8]) -> [UInt16]? {
        guard bytes.count % 2 == 0 else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var i = 0
        while i < bytes.count {
            units.append(UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)
            i += 2
        }
        return units
    }

    /// `str::from_utf8`: the bytes as a `String` when they are valid UTF-8.
    public static func validUTF8(_ bytes: [UInt8]) -> String? {
        let decoded = String(decoding: bytes, as: UTF8.self)
        return decoded.utf8.elementsEqual(bytes) ? decoded : nil
    }

    /// The code units as a `String` when they are valid UTF-16 (no unpaired surrogates).
    public static func validUTF16(_ units: [UInt16]) -> String? {
        let decoded = String(decoding: units, as: UTF16.self)
        return decoded.utf16.elementsEqual(units) ? decoded : nil
    }

    // MARK: This process's launch

    /// This process's raw arguments after the executable name (`std::env::args_os().skip(1)`).
    public static func currentArguments() -> [OSString] {
        #if os(Windows)
        return InstanceRelaunch.nativeValues(RUNE_LAUNCH_ARGUMENTS)
        #else
        let argc = Int(CommandLine.argc)
        guard argc > 1 else { return [] }
        var out: [OSString] = []
        out.reserveCapacity(argc - 1)
        for index in 1..<argc {
            guard let raw = CommandLine.unsafeArgv[index] else { continue }
            var bytes: [UInt8] = []
            var cursor = UnsafeRawPointer(raw).assumingMemoryBound(to: UInt8.self)
            while cursor.pointee != 0 {
                bytes.append(cursor.pointee)
                cursor += 1
            }
            out.append(OSString(bytes: bytes))
        }
        return out
        #endif
    }

    /// This process's working directory (`std::env::current_dir`), when readable.
    public static func currentDirectory() -> OSString? {
        #if os(Windows)
        return InstanceRelaunch.nativeValues(RUNE_LAUNCH_DIRECTORY).first
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        guard let path = getcwd(nil, 0) else { return nil }
        defer { free(path) }
        let bytes = UnsafeRawPointer(path).assumingMemoryBound(to: UInt8.self)
        return OSString(bytes: Array(UnsafeBufferPointer(start: bytes, count: strlen(path))))
        #else
        let path = FileManager.default.currentDirectoryPath
        return path.isEmpty ? nil : OSString(path)
        #endif
    }
}
