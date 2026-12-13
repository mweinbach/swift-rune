#if canImport(CRuneMedia) && (os(Linux) || os(Windows))
import CRuneMedia
import Foundation

/// Seekable, single-track WebM muxer. Only the current packet and the offsets of the size
/// fields stay in memory. Fixed-width VINTs let us close a cluster without moving its data.
internal final class WebMRecording {
    static let sampleRate: UInt32 = 48_000
    static let preSkip: UInt16 = 312
    static let unknownSize = Data([0x01, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])

    private let file: FileHandle
    private let segmentSizeOffset: UInt64
    private let durationOffset: UInt64
    private var clusterSizeOffset: UInt64?
    private var clusterStart: UInt64 = 0
    private var position: UInt64
    private var block = Data()

    private static func bytes<T: FixedWidthInteger>(_ n: T) -> Data {
        withUnsafeBytes(of: n.bigEndian) { Data($0) }
    }

    private static func unsigned(_ n: UInt64) -> Data {
        Data(bytes(n).suffix(max(1, 8 - n.leadingZeroBitCount / 8)))
    }

    static func vint(_ n: UInt64, fixed: Bool = false) -> Data {
        // All data bits set is the reserved unknown size.
        for width in (fixed ? 8 : 1)...8 {
            let marker: UInt64 = 1 << (width * 7)
            if n <= marker - 2 { return Data(bytes(marker | n).suffix(width)) }
        }
        return unknownSize
    }

    private static func element(_ id: UInt64, _ body: Data) -> Data {
        unsigned(id) + vint(UInt64(body.count)) + body
    }

    private static func integer(_ id: UInt64, _ value: UInt64) -> Data {
        element(id, unsigned(value))
    }

    static func opusHead(channels: UInt16, rate: UInt32, preSkip: UInt16) -> Data {
        var head = Data("OpusHead".utf8)
        head.append(contentsOf: [1, UInt8(min(2, max(1, channels)))])
        withUnsafeBytes(of: preSkip.littleEndian) { head.append(contentsOf: $0) }
        withUnsafeBytes(of: rate.littleEndian) { head.append(contentsOf: $0) }
        head.append(contentsOf: [0, 0, 0]) // Unity gain, mono/stereo mapping.
        return head
    }

    private static func header() -> Data {
        var ebml = integer(0x4286, 1)
        ebml += integer(0x42f7, 1)
        ebml += integer(0x42f2, 4)
        ebml += integer(0x42f3, 8)
        ebml += element(0x4282, Data("webm".utf8))
        ebml += integer(0x4287, 4)
        ebml += integer(0x4285, 2)
        return element(0x1a45dfa3, ebml)
    }

    private static func tracks(channels: UInt16, rate: UInt32, preSkip: UInt16) -> Data {
        let head = opusHead(channels: channels, rate: rate, preSkip: preSkip)
        let delay = UInt64(preSkip) * 1_000_000_000 / UInt64(sampleRate)
        var entry = integer(0xd7, 1)
        entry += integer(0x73c5, 1)
        entry += integer(0x83, 2) // Audio track
        entry += element(0x86, Data("A_OPUS".utf8))
        entry += element(0x63a2, head)
        entry += integer(0x56aa, delay)
        entry += integer(0x56bb, 80_000_000)
        var audio = element(0xb5, bytes(Double(sampleRate).bitPattern))
        audio += integer(0x9f, UInt64(min(2, max(1, channels))))
        entry += element(0xe1, audio)
        return element(0x1654ae6b, element(0xae, entry))
    }

    init(url: URL, channels: UInt16, inputRate: UInt32 = WebMRecording.sampleRate,
         preSkip: UInt16 = WebMRecording.preSkip) throws {
        var data = Self.header()
        data += Self.unsigned(0x18538067)
        segmentSizeOffset = UInt64(data.count)
        data += Self.unknownSize
        var info = Self.integer(0x2ad7b1, 1_000_000) // One millisecond per tick
        let app = Data("rune-media".utf8)
        info += Self.element(0x4d80, app)
        info += Self.element(0x5741, app)
        info += Self.element(0x4489, Self.bytes(Double.zero.bitPattern))
        data += Self.element(0x1549a966, info)
        durationOffset = UInt64(data.count - 8)
        data += Self.tracks(channels: channels, rate: inputRate, preSkip: preSkip)
        position = UInt64(data.count)
        try data.write(to: url, options: .withoutOverwriting)
        file = try FileHandle(forWritingTo: url)
        try file.seek(toOffset: position)
    }

    private func closeCluster() throws {
        guard let offset = clusterSizeOffset else { return }
        try file.seek(toOffset: offset)
        try file.write(contentsOf: Self.vint(position - offset - 8, fixed: true))
        try file.seek(toOffset: position)
        clusterSizeOffset = nil
    }

    func append(timestampMS: UInt64, packet: ArraySlice<UInt8>) throws {
        if packet.isEmpty { return }
        if clusterSizeOffset == nil || timestampMS < clusterStart || timestampMS - clusterStart >= 5_000 {
            try closeCluster()
            var cluster = Self.unsigned(0x1f43b675)
            clusterSizeOffset = position + UInt64(cluster.count)
            cluster += Self.unknownSize
            cluster += Self.integer(0xe7, timestampMS)
            try file.write(contentsOf: cluster)
            position += UInt64(cluster.count)
            clusterStart = timestampMS
        }
        block.removeAll(keepingCapacity: true)
        block.append(0xa3)
        block += Self.vint(UInt64(packet.count) + 4)
        block.append(0x81) // Track 1
        block += Self.bytes(UInt16(timestampMS - clusterStart))
        block.append(0x80) // Keyframe
        block.append(contentsOf: packet)
        try file.write(contentsOf: block)
        position += UInt64(block.count)
    }

    func finish(durationMS: Double) throws {
        try closeCluster()
        try file.seek(toOffset: durationOffset)
        try file.write(contentsOf: Self.bytes((durationMS.isFinite && durationMS >= 0 ? durationMS : 0).bitPattern))
        try file.seek(toOffset: segmentSizeOffset)
        try file.write(contentsOf: Self.vint(position - segmentSizeOffset - 8, fixed: true))
        try file.close()
    }
}

/// Accept any capture packet size, but give libopus exactly one 20 ms frame per call.
/// The padded final frame never extends the recorded duration in the WebM metadata.
internal final class OpusRecording {
    private let encoder: OpaquePointer
    private let webm: WebMRecording
    private var frame: [Float]
    private var used = 0
    private var packet = [UInt8](repeating: 0, count: 4_000)
    private var timestampMS: UInt64 = 0

    init(url: URL, channels: UInt16) throws {
        var error = [CChar](repeating: 0, count: 512)
        let size = error.count
        guard let handle = rune_mic_opus_open(channels, &error, size) else { throw RecorderError.native(error) }
        do {
            webm = try WebMRecording(url: url, channels: channels)
        } catch {
            rune_mic_opus_close(handle)
            throw error
        }
        encoder = handle
        frame = Array(repeating: 0, count: 960 * Int(channels))
    }

    deinit { rune_mic_opus_close(encoder) }

    func append(_ samples: ArraySlice<Float>) throws {
        var input = samples
        while !input.isEmpty {
            let count = min(frame.count - used, input.count)
            frame.replaceSubrange(used..<(used + count), with: input.prefix(count))
            used += count
            input = input.dropFirst(count)
            if used == frame.count { try encode() }
        }
    }

    private func encode() throws {
        let capacity = packet.count
        let count = Int(rune_mic_opus_encode(encoder, frame, frame.count, &packet, capacity))
        guard count >= 0 && count <= capacity else { throw RecorderError("Opus encoding failed (error \(count))") }
        try webm.append(timestampMS: timestampMS, packet: packet.prefix(count))
        timestampMS += 20
        used = 0
    }

    func finish(duration: Double) throws {
        if used > 0 {
            for index in used..<frame.count { frame[index] = 0 }
            try encode()
        }
        try webm.finish(durationMS: duration * 1_000)
    }
}
#endif
