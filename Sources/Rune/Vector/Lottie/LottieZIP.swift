// rune-core/src/vector/lottie/zip.rs
import Foundation

/// Validate the entire central directory and all local ranges before inflating
/// any entry. No archive paths are ever passed to a filesystem API.
struct LottieZIP: Sendable {
    private(set) var files: [String: [UInt8]] = [:]
    private(set) var order: [String] = []
    private(set) var total = 0

    private struct Entry {
        let name: String
        let method: Int
        let crc: UInt32
        let size: Int
        let data: Range<Int>
    }

    private static func ratioCap(_ compressed: Int, _ limits: DotLottieLimits) -> Int {
        guard limits.maxCompressionRatio > 0 else { return .max }
        let (cap, overflow) = compressed.multipliedReportingOverflow(by: limits.maxCompressionRatio)
        return overflow ? .max : max(1_024, cap)
    }

    private static func checkRatio(_ compressed: Int, _ uncompressed: Int, _ limits: DotLottieLimits) throws {
        if uncompressed > 0, compressed == 0 || uncompressed > ratioCap(compressed, limits) {
            throw LottieError.archiveCompressionRatioExceeded(compressed: compressed, decompressed: uncompressed,
                                                             maxRatio: limits.maxCompressionRatio)
        }
    }

    init(_ bytes: [UInt8], _ limits: DotLottieLimits) throws {
        guard bytes.count <= limits.maxArchiveBytes else {
            throw LottieError.archiveSizeLimitExceeded(bytes: bytes.count, max: limits.maxArchiveBytes)
        }
        let entries = try Directory(bytes: bytes, limits: limits).read()
        for entry in entries {
            let compressed = entry.data.count
            let cap = min(limits.maxEntryBytes, limits.maxTotalDecompressedBytes - total)
            var output: [UInt8] = []
            if entry.method == 0 {
                guard compressed == entry.size else { throw LottieError.invalidArchive("stored zip entry length mismatch") }
                guard compressed <= cap else { throw LottieError.archiveSizeLimitExceeded(bytes: compressed, max: cap) }
                output = Array(bytes[entry.data])
            } else {
                // Neither the advertised output length nor the CRC can be trusted here.
                let bound = min(cap, Self.ratioCap(compressed, limits))
                output.reserveCapacity(min(bound, min(compressed, 32 * 1024) * 2))
                do {
                    _ = try Deflate.inflateRawStream(Array(bytes[entry.data]), out: &output, maxBytes: bound)
                } catch let DeflateError.limitExceeded(needed) {
                    if let needed { try Self.checkRatio(compressed, needed, limits) }
                    throw LottieError.archiveSizeLimitExceeded(bytes: needed ?? .max, max: bound)
                } catch {
                    throw LottieError.invalidArchive("malformed DEFLATE stream in zip entry")
                }
                guard output.count == entry.size else {
                    throw LottieError.invalidArchive("decompressed length mismatch for \(entry.name)")
                }
            }
            try Self.checkRatio(compressed, output.count, limits)
            guard Deflate.crc32(output[...]) == entry.crc else {
                throw LottieError.invalidArchive("CRC mismatch for \(entry.name)")
            }
            total += output.count
            order.append(entry.name)
            files[entry.name] = output
        }
    }

    private struct Directory {
        let bytes: [UInt8]
        let limits: DotLottieLimits

        // Fixed-width fields are only read after checking the enclosing header.
        func u16(_ pos: Int) -> Int { Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8) }
        func u32(_ pos: Int) -> UInt32 { UInt32(u16(pos)) | (UInt32(u16(pos + 2)) << 16) }

        func size(_ pos: Int) throws -> Int {
            let raw = u32(pos)
            guard raw != .max, let size = Int(exactly: raw) else {
                throw LottieError.invalidArchive("ZIP64 and out-of-range entry sizes are not supported")
            }
            return size
        }

        func endOffset(_ pos: Int, _ length: Int, _ bound: Int) throws -> Int {
            guard pos <= bound, length <= bound - pos else { throw LottieError.invalidArchive("zip field out of bounds") }
            return pos + length
        }

        func findEnd() throws -> Int {
            guard bytes.count >= 22 else { throw LottieError.invalidArchive("zip archive truncated (< 22 bytes)") }
            let start = bytes.count - 22
            for p in stride(from: start, through: max(0, start - 65_535), by: -1) {
                if u32(p) == 0x0605_4b50, u16(p + 20) == start - p { return p }
            }
            throw LottieError.invalidArchive("end of central directory not found")
        }

        func read() throws -> [Entry] {
            let end = try findEnd(), count = u16(end + 10)
            guard u16(end + 4) == 0, u16(end + 6) == 0, u16(end + 8) == count else {
                throw LottieError.invalidArchive("multi-disk zip archives are not supported")
            }
            guard count != 65_535 else { throw LottieError.invalidArchive("ZIP64 archives are not supported") }
            guard count <= limits.maxEntries else {
                throw LottieError.archiveEntryLimitExceeded(count: count, max: limits.maxEntries)
            }
            let start = try size(end + 16)
            let stop = try endOffset(start, size(end + 12), end)
            var pos = start, declared = 0
            var paths: Set<String> = []
            var ranges: [Range<Int>] = []
            var pending: [Entry] = []
            for _ in 0..<count {
                let nameStart = try endOffset(pos, 46, stop)
                guard u32(pos) == 0x0201_4b50 else { throw LottieError.invalidArchive("invalid central directory signature") }
                let platform = u16(pos + 4) >> 8, flags = u16(pos + 8), method = u16(pos + 10)
                let crc = u32(pos + 16), compressed = try size(pos + 20), uncompressed = try size(pos + 24)
                let attributes = u32(pos + 38), local = try size(pos + 42)
                guard flags & 1 == 0 else { throw LottieError.invalidArchive("encrypted zip entries are not supported") }
                guard method == 0 || method == 8 else { throw LottieError.invalidArchive("unsupported compression method \(method)") }
                if platform == 3 || platform == 19, (attributes >> 16) & 0o170000 == 0o120000 {
                    throw LottieError.archivePathTraversal("symbolic links are forbidden in .lottie archives")
                }
                let nameEnd = try endOffset(nameStart, u16(pos + 28), stop)
                let next = try endOffset(nameEnd, u16(pos + 30) + u16(pos + 32), stop)
                let raw = bytes[nameStart..<nameEnd]
                guard let name = String(validating: raw, as: UTF8.self) else {
                    throw LottieError.invalidArchive("zip entry name is not valid UTF-8")
                }
                let clean = try normalizeArchivePath(name)
                guard uncompressed <= limits.maxEntryBytes else {
                    throw LottieError.archiveSizeLimitExceeded(bytes: uncompressed, max: limits.maxEntryBytes)
                }
                let (sum, overflow) = declared.addingReportingOverflow(uncompressed)
                guard !overflow, sum <= limits.maxTotalDecompressedBytes else {
                    throw LottieError.archiveSizeLimitExceeded(bytes: overflow ? .max : sum, max: limits.maxTotalDecompressedBytes)
                }
                declared = sum
                try checkRatio(compressed, uncompressed, limits)
                let data = try validateLocal(local, before: start, name: raw, method: method, crc: crc,
                                             compressed: compressed, uncompressed: uncompressed)
                ranges.append(local..<data.upperBound)
                if let clean {
                    guard paths.insert(clean).inserted else { throw LottieError.invalidArchive("duplicate entry \(clean)") }
                    pending.append(Entry(name: clean, method: method, crc: crc, size: uncompressed, data: data))
                }
                pos = next
            }
            guard pos == stop else { throw LottieError.invalidArchive("central directory size mismatch") }
            ranges.sort { $0.lowerBound < $1.lowerBound }
            for (a, b) in zip(ranges, ranges.dropFirst()) where a.upperBound > b.lowerBound {
                throw LottieError.invalidArchive("overlapping zip entries")
            }
            return pending
        }

        func validateLocal(_ pos: Int, before end: Int, name: ArraySlice<UInt8>, method: Int, crc: UInt32,
                           compressed: Int, uncompressed: Int) throws -> Range<Int> {
            let start = try endOffset(pos, 30, end)
            guard u32(pos) == 0x0403_4b50 else { throw LottieError.invalidArchive("invalid local file header signature") }
            let flags = u16(pos + 6)
            guard flags & 1 == 0, u16(pos + 8) == method else {
                throw LottieError.invalidArchive("encrypted or inconsistent local file header")
            }
            if flags & 8 == 0 {
                guard u32(pos + 14) == crc, try size(pos + 18) == compressed, try size(pos + 22) == uncompressed else {
                    throw LottieError.invalidArchive("local and central CRC or sizes differ")
                }
            }
            let nameEnd = try endOffset(start, u16(pos + 26), end)
            guard bytes[start..<nameEnd].elementsEqual(name) else {
                throw LottieError.invalidArchive("local and central entry names differ")
            }
            let data = try endOffset(nameEnd, u16(pos + 28), end)
            return data..<(try endOffset(data, compressed, end))
        }
    }
}
