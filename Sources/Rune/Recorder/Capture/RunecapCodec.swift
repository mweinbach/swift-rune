import Foundation
import RuneRef

extension Runecap {
    // The fixed header uses the same count order for the early allocation
    // bounds and the post-decode consistency check.
    private static let headerCounts: [(field: String, limit: Int, minimumSize: Int)] = [
        ("frame_count", maxFrames, 8), ("element_count", maxElements, 6),
        ("semantic_node_count", maxSemanticNodes, 12), ("semantic_delta_count", maxSemanticDeltas, 12)
    ]

    /// Validate the fixed-size prefix before allocating a buffer for the JSON.
    public static func readHeader(_ bytes: [UInt8], maxBytes: Int = maxDecodeBytes) throws -> Header {
        guard bytes.count >= headerLength else { throw RunecapError.truncatedHeader(actual: bytes.count) }
        guard bytes.starts(with: magic) else { throw RunecapError.badMagic }

        func u16(_ i: Int) -> UInt16 { UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8) }
        func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | (UInt32(u16(i + 2)) << 16) }

        guard u16(8) == version else { throw RunecapError.unsupportedVersion(u16(8)) }
        let flags = u16(10)
        guard flags & ~3 == 0 else { throw RunecapError.unknownFlags(flags & ~3) }
        guard u32(32) == 0 else { throw RunecapError.nonZeroReserved(u32(32)) }
        let limit = max(0, min(maxBytes, maxDecodeBytes)) - headerLength
        guard let length = Int(exactly: u32(12)), length <= limit else {
            throw RunecapError.payloadTooLarge(size: Int(clamping: u32(12)), limit: max(0, limit))
        }
        let counts = SIMD4(u32(16), u32(20), u32(24), u32(28))
        for (i, rule) in headerCounts.enumerated() {
            let bound = min(rule.limit, length / rule.minimumSize)
            guard counts[i] <= bound else {
                throw RunecapError.countOutOfBounds(field: rule.field, count: counts[i], max: bound)
            }
        }
        return Header(
            version: version, flags: flags, payloadLength: u32(12),
            frameCount: counts.x, elementCount: counts.y,
            semanticNodeCount: counts.z, semanticDeltaCount: counts.w,
            blake3: Array(bytes[36..<headerLength])
        )
    }

    public static func decode(_ bytes: [UInt8], maxBytes: Int = maxDecodeBytes) throws -> Runecap {
        let limit = min(maxBytes, maxDecodeBytes)
        guard bytes.count <= limit else { throw RunecapError.payloadTooLarge(size: bytes.count, limit: limit) }
        let header = try readHeader(bytes, maxBytes: limit)
        let payload = bytes[headerLength...]
        guard payload.count == header.payloadLength else {
            throw RunecapError.payloadLengthMismatch(declared: Int(header.payloadLength), actual: payload.count)
        }
        guard digest(bytes) == header.blake3 else { throw RunecapError.checksumMismatch }
        var json = try RunecapJSONReader(payload)
        let capture = try json.runecap()
        try json.finish()
        guard capture.schemaVersion == version else {
            throw RunecapError.unsupportedVersion(capture.schemaVersion)
        }
        let declared = Set(capture.timelineElements.map(\.id))
        for frame in capture.timelineFrames {
            for delta in frame.deltas where !declared.contains(delta.id) {
                throw RunecapError.invalidPayload("timelineDelta id \(delta.id) not declared in timelineElements")
            }
        }
        let counts = SIMD4(header.frameCount, header.elementCount, header.semanticNodeCount, header.semanticDeltaCount)
        let actual = SIMD4(capture.timelineFrames.count, capture.timelineElements.count,
                           capture.semantic.nodes.count, capture.semanticDeltas.count)
        for (i, rule) in headerCounts.enumerated() where counts[i] != actual[i] {
            throw RunecapError.headerCountMismatch(field: rule.field, header: counts[i], actual: actual[i])
        }
        guard header.isTruncated == capture.truncation.truncated else {
            throw RunecapError.headerFlagMismatch("truncated")
        }
        guard header.isPrivacyStrict == capture.privacy.isStrict else {
            throw RunecapError.headerFlagMismatch("privacy_strict")
        }
        return capture
    }

    public static func decode(_ data: Data, maxBytes: Int = maxDecodeBytes) throws -> Runecap {
        let limit = min(maxBytes, maxDecodeBytes)
        guard data.count <= limit else { throw RunecapError.payloadTooLarge(size: data.count, limit: limit) }
        return try decode(Array(data), maxBytes: limit)
    }

    #if !os(WASI)
    /// Read at most the declared bounded length plus one byte to detect trailing data.
    public static func read(from url: URL, maxBytes: Int = maxDecodeBytes) throws -> Runecap {
        guard url.isFileURL else { throw RunecapError.invalidPayload("expected a file URL") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var bytes: [UInt8] = []
        func fill(through end: Int) throws {
            while bytes.count < end {
                guard let chunk = try handle.read(upToCount: min(64 * 1024, end - bytes.count)),
                      !chunk.isEmpty else { return }
                bytes.append(contentsOf: chunk)
            }
        }
        try fill(through: headerLength)
        let header = try readHeader(bytes, maxBytes: maxBytes)
        try fill(through: headerLength + Int(header.payloadLength) + 1)
        return try decode(bytes, maxBytes: maxBytes)
    }
    #endif

    private static func digest(_ bytes: [UInt8]) -> [UInt8] {
        var input: [UInt8] = []
        input.reserveCapacity(bytes.count - 32)
        input.append(contentsOf: bytes[..<36])
        input.append(contentsOf: bytes[headerLength...])
        return Blake3.hash(input)
    }

    /// Encode and update the capture in place, including all reported dropped
    /// counts and the state carried over from the dropped timeline prefix.
    public mutating func encode(maxBytes: Int = defaultMaxBytes) throws -> [UInt8] {
        guard maxBytes >= Self.minBytes else {
            throw RunecapError.budgetTooSmall(required: Self.minBytes, limit: maxBytes)
        }
        let budget = min(maxBytes, Self.maxDecodeBytes)
        schemaVersion = Self.version
        truncation.byteBudget = budget
        truncation.encodedBytes = 0
        try fit(budget: budget)
        var writer = RunecapJSONWriter(capacity: truncation.encodedBytes)
        writer.runecap(self)
        guard writer.count == truncation.encodedBytes - Self.headerLength else {
            throw RunecapError.invalidPayload("incorrect byte count")
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(truncation.encodedBytes)
        bytes.append(contentsOf: Self.magic)
        func append<I: FixedWidthInteger>(_ n: I) {
            withUnsafeBytes(of: n.littleEndian) { bytes.append(contentsOf: $0) }
        }
        append(Self.version)
        append(UInt16((privacy.isStrict ? 1 : 0) | (truncation.truncated ? 2 : 0)))
        append(UInt32(writer.count))
        append(UInt32(timelineFrames.count))
        append(UInt32(timelineElements.count))
        append(UInt32(semantic.nodes.count))
        append(UInt32(semanticDeltas.count))
        append(UInt32(0))
        bytes.append(contentsOf: repeatElement(0, count: 32))
        bytes.append(contentsOf: writer.bytes)
        bytes.replaceSubrange(36..<Self.headerLength, with: Self.digest(bytes))
        return bytes
    }

    public func encoded(maxBytes: Int = defaultMaxBytes) throws -> [UInt8] {
        var copy = self
        return try copy.encode(maxBytes: maxBytes)
    }
}
