import Foundation

/// Bounded streaming gzip (RFC 1952) and DEFLATE (RFC 1951) decompression for SVGZ inputs
/// (`crates/rune-image/src/gzip.rs`).
///
/// Stops inflating as soon as the uncompressed output would exceed `maxBytes` and caps buffer
/// reservations to `maxBytes`, so a compressed bomb cannot allocate past the limit.
public enum ImageGzip: Sendable {
    public static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        Deflate.crc32(bytes)
    }

    private static func malformed() -> ImageLoadError {
        ImageLoadError("SVG: provided data has a malformed GZip content")
    }

    private static func tooLarge() -> ImageLoadError {
        ImageLoadError("SVG is too large")
    }

    /// Decompresses one or more concatenated gzip members into a buffer capped at `maxBytes`.
    public static func decompress(_ data: Data, maxBytes: Int) throws -> Data {
        let bytes = Array(data)
        let out = try decompress(bytes, maxBytes: maxBytes)
        return Data(out)
    }

    /// Decompresses one or more concatenated gzip members into a `[UInt8]` capped at `maxBytes`.
    public static func decompress(_ bytes: [UInt8], maxBytes: Int) throws -> [UInt8] {
        guard maxBytes >= 0 else { throw tooLarge() }
        let initCap = min(min(bytes.count.saturatingMul2, maxBytes), 64 * 1024)
        var out: [UInt8] = []
        out.reserveCapacity(initCap)
        var pos = 0
        var members = 0, emptyMembers = 0
        while true {
            let before = out.count
            pos = try decompressMember(bytes, start: pos, out: &out, maxBytes: maxBytes)
            members += 1
            if out.count == before { emptyMembers += 1 }
            guard members <= 4_096, emptyMembers <= 64 else { throw malformed() }
            if pos >= bytes.count { break }
            if bytes.count - pos < 2 || bytes[pos] != 0x1f || bytes[pos + 1] != 0x8b {
                break
            }
        }
        return out
    }

    private static func decompressMember(_ bytes: [UInt8], start: Int, out: inout [UInt8], maxBytes: Int) throws -> Int {
        guard bytes.count - start >= 10 else { throw malformed() }
        if bytes[start] != 0x1f || bytes[start + 1] != 0x8b || bytes[start + 2] != 8 || (bytes[start + 3] & 0xe0) != 0 {
            throw malformed()
        }
        let flg = bytes[start + 3]
        var pos = start + 10
        if (flg & 0x04) != 0 {
            guard bytes.count - pos >= 2 else { throw malformed() }
            let xlen = Int(UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8))
            guard bytes.count - pos >= 2 + xlen else { throw malformed() }
            pos += 2 + xlen
        }
        if (flg & 0x08) != 0 {
            pos = try skipNul(bytes, pos: pos)
        }
        if (flg & 0x10) != 0 {
            pos = try skipNul(bytes, pos: pos)
        }
        if (flg & 0x02) != 0 {
            guard bytes.count - pos >= 2 else { throw malformed() }
            pos += 2
        }

        let memberOutStart = out.count
        let afterPos = try inflateRawDeflate(bytes, start: pos, out: &out, maxBytes: maxBytes)
        guard bytes.count - afterPos >= 8 else { throw malformed() }
        let t = afterPos
        let wantCRC = UInt32(bytes[t])
            | (UInt32(bytes[t + 1]) << 8)
            | (UInt32(bytes[t + 2]) << 16)
            | (UInt32(bytes[t + 3]) << 24)
        let wantSize = UInt32(bytes[t + 4])
            | (UInt32(bytes[t + 5]) << 8)
            | (UInt32(bytes[t + 6]) << 16)
            | (UInt32(bytes[t + 7]) << 24)
        let memberSlice = out[memberOutStart..<out.count]
        if crc32(memberSlice) != wantCRC || UInt32(truncatingIfNeeded: memberSlice.count) != wantSize {
            throw malformed()
        }
        return afterPos + 8
    }

    internal static func inflateRawDeflate(
        _ bytes: [UInt8], start: Int = 0, out: inout [UInt8], maxBytes: Int
    ) throws -> Int {
        do {
            return try Deflate.inflateRawStream(bytes, start: start, out: &out, maxBytes: maxBytes)
        } catch DeflateError.limitExceeded {
            throw tooLarge()
        } catch {
            throw malformed()
        }
    }

    private static func skipNul(_ bytes: [UInt8], pos: Int) throws -> Int {
        var i = pos
        while i < bytes.count {
            if bytes[i] == 0 { return i + 1 }
            i += 1
        }
        throw malformed()
    }
}

private extension Int {
    var saturatingMul2: Int {
        let (val, overflow) = self.multipliedReportingOverflow(by: 2)
        return overflow ? Int.max : val
    }
}
