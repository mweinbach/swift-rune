import Foundation

/// The CLI only has to add stored files to an aapt2 archive. Existing
/// compressed payloads can be copied verbatim without a ZIP dependency.
enum AndroidZIP {
    private static let localHeader: UInt32 = 0x04034b50
    private static let centralHeader: UInt32 = 0x02014b50
    private static let directoryEnd: UInt32 = 0x06054b50
    private static let descriptor: UInt16 = 0x0008

    struct Entry {
        let name: String
        let data: Data
    }

    struct Record {
        let name: String
        var versionMade: UInt16 = 20, versionNeeded: UInt16 = 20, flags: UInt16 = 0, method: UInt16 = 0
        var time: UInt16 = 0, date: UInt16 = 0x21   // 1980-01-01 00:00
        var crc: UInt32
        var size: UInt32
        var internalAttributes: UInt16 = 0, externalAttributes: UInt32 = 0
        var localExtra = Data(), centralExtra = Data(), comment = Data()
        var payload: Data
    }

    static func normalize(_ raw: String) throws -> String {
        guard !raw.isEmpty else { throw CLIError("ZIP entry path cannot be empty") }
        guard !raw.utf8.contains(0) else { throw CLIError("ZIP entry path contains forbidden NUL byte") }
        let path = raw.replacingOccurrences(of: "\\", with: "/")
        guard !path.hasPrefix("/") else { throw CLIError("ZIP entry path must be relative: \(raw)") }
        let parts = path.split(separator: "/").filter { $0 != "." }
        guard let first = parts.first else { throw CLIError("invalid ZIP entry path: \(raw)") }
        if let letter = first.utf8.first, (65...90).contains(letter) || (97...122).contains(letter),
           first.utf8.dropFirst().first == 58 {
            throw CLIError("ZIP entry path cannot contain a Windows drive prefix: \(raw)")
        }
        guard !parts.contains("..") else { throw CLIError("ZIP entry path contains forbidden `..` segment: \(raw)") }
        let result = parts.joined(separator: "/")
        guard result.utf8.count <= Int(UInt16.max) else { throw CLIError("ZIP entry name exceeds 65535 bytes") }
        return result
    }

    private static let crcTable: [UInt32] = (0...255).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xedb88320) }
        return crc
    }

    static func crc32(_ data: Data) -> UInt32 {
        crcTable.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var crc = UInt32.max
                for byte in bytes { crc = (crc >> 8) ^ table[Int(UInt8(truncatingIfNeeded: crc) ^ byte)] }
                return ~crc
            }
        }
    }

    /// Extras replace matching paths in the base APK. Duplicate paths
    /// within either input are rejected after slash normalization.
    static func write(_ entries: [Entry], merging base: Data? = nil) throws -> Data {
        var names = Set<String>()
        let added = try entries.map { entry in
            let name = try normalize(entry.name)
            guard names.insert(name).inserted else { throw CLIError("duplicate ZIP entry path: \(name)") }
            guard let size = UInt32(exactly: entry.data.count) else { throw CLIError("ZIP entry `\(name)` exceeds 4 GiB limit") }
            return Record(name: name, crc: crc32(entry.data), size: size, payload: entry.data)
        }
        let kept = try base.map { try read($0).filter { !names.contains($0.name) } } ?? []
        let records = kept + added
        guard let count = UInt16(exactly: records.count) else { throw CLIError("APK exceeds 65535 ZIP entries") }
        let payloadSize = records.reduce(0) { $0 + $1.payload.count }
        _ = try position(payloadSize)
        var output = Data(capacity: payloadSize), directory = Data()

        for item in records {
            let offset = try position(output.count)
            // Copy the central directory's final sizes to both headers so
            // streaming inputs no longer require trailing data descriptors.
            var common = Data()
            common.zipAppend(item.versionNeeded)
            common.zipAppend(item.flags & ~descriptor)
            common.zipAppend(item.method)
            common.zipAppend(item.time)
            common.zipAppend(item.date)
            common.zipAppend(item.crc)
            common.zipAppend(try position(item.payload.count))
            common.zipAppend(item.size)
            common.zipAppend(UInt16(item.name.utf8.count))

            output.zipAppend(localHeader)
            output.append(common)
            output.zipAppend(UInt16(item.localExtra.count))
            output.append(contentsOf: item.name.utf8)
            output.append(item.localExtra)
            output.append(item.payload)

            directory.zipAppend(centralHeader)
            directory.zipAppend(item.versionMade)
            directory.append(common)
            directory.zipAppend(UInt16(item.centralExtra.count))
            directory.zipAppend(UInt16(item.comment.count))
            directory.zipAppend(UInt16(0))
            directory.zipAppend(item.internalAttributes)
            directory.zipAppend(item.externalAttributes)
            directory.zipAppend(offset)
            directory.append(contentsOf: item.name.utf8)
            directory.append(item.centralExtra)
            directory.append(item.comment)
        }
        let start = try position(output.count)
        _ = try position(output.count + directory.count)
        output.append(directory)
        output.zipAppend(directoryEnd)
        output.zipAppend(UInt32(0))
        output.zipAppend(count)
        output.zipAppend(count)
        output.zipAppend(try position(directory.count))
        output.zipAppend(start)
        output.zipAppend(UInt16(0))
        return output
    }

    private static func position(_ size: Int) throws -> UInt32 {
        guard let value = UInt32(exactly: size) else { throw CLIError("APK exceeds 4 GiB standard ZIP limit") }
        return value
    }

    static func read(_ data: Data) throws -> [Record] {
        guard data.count >= 22 else { throw CLIError("input is too small to be a valid ZIP archive") }
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            // Check each fixed-size header and its variable fields before
            // loading. ZIP headers need not be aligned, even within one file.
            func word(_ at: Int) -> UInt16 {
                UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt16.self))
            }
            func long(_ at: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self))
            }
            func bytes(_ from: Int, _ to: Int) -> Data {
                data[(data.startIndex + from)..<(data.startIndex + to)]
            }
            let last = raw.count - 22
            let candidates = stride(from: last, through: max(0, last - 65535), by: -1)
            guard let end = candidates.first(where: { long($0) == directoryEnd && $0 + Int(word($0 + 20)) == last }) else {
                throw CLIError("missing ZIP End of Central Directory record")
            }
            let count = word(end + 10)
            guard long(end + 4) == 0, word(end + 8) == count else { throw CLIError("multi-disk ZIP is unsupported") }
            let start = Int(long(end + 16)), limit = start + Int(long(end + 12))
            guard limit <= end else { throw CLIError("corrupt ZIP central directory exceeds archive") }
            var entries = [Record](), names = Set<String>(), pos = start
            for _ in 0..<count {
                guard pos + 46 <= limit else { throw CLIError("truncated ZIP central directory header") }
                guard long(pos) == centralHeader else { throw CLIError("invalid ZIP central directory signature") }
                let nameEnd = pos + 46 + Int(word(pos + 28))
                let extraEnd = nameEnd + Int(word(pos + 30))
                let next = extraEnd + Int(word(pos + 32))
                guard next <= limit else { throw CLIError("truncated ZIP central directory variable fields") }
                guard let rawName = String(data: bytes(pos + 46, nameEnd), encoding: .utf8) else {
                    throw CLIError("non-UTF-8 entry name in base APK ZIP")
                }
                let name = try normalize(rawName)
                guard names.insert(name).inserted else { throw CLIError("duplicate ZIP entry path in archive: \(name)") }
                let local = Int(long(pos + 42))
                guard local + 30 <= start else { throw CLIError("corrupt ZIP local header offset") }
                guard long(local) == localHeader else { throw CLIError("invalid ZIP local file header signature") }
                let localNameEnd = local + 30 + Int(word(local + 26))
                let dataStart = localNameEnd + Int(word(local + 28))
                let dataEnd = dataStart + Int(long(pos + 20))
                guard dataEnd <= start else { throw CLIError("truncated ZIP entry payload") }
                let record = Record(name: name, versionMade: word(pos + 4), versionNeeded: word(pos + 6),
                                    flags: word(pos + 8), method: word(pos + 10),
                                    time: word(pos + 12), date: word(pos + 14), crc: long(pos + 16), size: long(pos + 24),
                                    internalAttributes: word(pos + 36), externalAttributes: long(pos + 38),
                                    localExtra: bytes(localNameEnd, dataStart), centralExtra: bytes(nameEnd, extraEnd),
                                    comment: bytes(extraEnd, next), payload: bytes(dataStart, dataEnd))
                entries.append(record)
                pos = next
            }
            return entries
        }
    }
}

private extension Data {
    mutating func zipAppend<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
