import Foundation

/// Container and codec priming, edit ranges and end padding.
internal enum AudioContainerTrim: Equatable {
    case iTunes(delay: UInt64, padding: UInt64, samples: UInt64)
    case editList(delay: UInt64, keep: UInt64?)

    static func iTunes(_ text: String) -> Self? {
        iTunes(bytes: text.utf8)
    }

    /// Read the four leading hexadecimal fields without copying a potentially large data box.
    /// Validate the entire UTF-8 payload, including any fields following the sample count.
    private static func iTunes<Bytes: Sequence>(bytes: Bytes) -> Self? where Bytes.Element == UInt8 {
        var iterator = bytes.makeIterator()
        var parser = UTF8.ForwardParser()
        var fields = [UInt64](repeating: 0, count: 4)
        var index = 0
        var signed = false
        var hasDigits = false
        scan: while true {
            switch parser.parseScalar(from: &iterator) {
            case .error: return nil
            case .emptyInput:
                if hasDigits { index += 1 }
                break scan
            case .valid(let encoded):
                guard index < 4 else { continue }
                let scalar = UTF8.decode(encoded)
                if scalar.properties.isWhitespace {
                    if hasDigits {
                        index += 1
                        hasDigits = false
                        signed = false
                    } else if signed { return nil }
                    continue
                }
                if !signed && !hasDigits && scalar == "+" {
                    signed = true
                    continue
                }
                let digit: UInt32
                switch scalar.value {
                case 48...57: digit = scalar.value - 48
                case 65...70: digit = scalar.value - 55
                case 97...102: digit = scalar.value - 87
                default: return nil
                }
                guard fields[index] <= UInt64.max >> 4 else { return nil }
                fields[index] = fields[index] << 4 | UInt64(digit)
                hasDigits = true
            }
        }
        guard index == 4, fields[1] != 0 || fields[2] != 0 || fields[3] != 0 else { return nil }
        return .iTunes(delay: fields[1], padding: fields[2], samples: fields[3])
    }

    private static func iTunes(userData: ISOBoxes) -> Self? {
        guard let meta = userData.first("meta")?.dropping(4)?.first("ilst") else { return nil }
        for (type, content) in meta where type == "----" {
            guard let name = content.first("name")?.dropping(4)?.bytes, name.count == 8,
                  name.elementsEqual("itunsmpb".utf8, by: { $0 | 0x20 == $1 }),
                  let data = content.first("data")?.dropping(8)?.bytes,
                  let tag = iTunes(bytes: data) else { continue }
            return tag
        }
        return nil
    }

    /// Xing/Info is only valid in the first MPEG Layer III frame. Account for the
    /// decoder's own 529-sample latency in the LAME encoder delay and end padding.
    static func mp3(_ bytes: UnsafeRawBufferPointer) -> (payloadOffset: Int, edit: Self?)? {
        var start = 0
        while bytes.count - start >= 10, bytes[start..<(start + 3)].elementsEqual("ID3".utf8) {
            let version = bytes[start + 3]
            guard (2...4).contains(version) else { return nil }
            var size = 0
            for digit in bytes[(start + 6)..<(start + 10)] {
                guard digit < 128 else { return nil }
                size = (size << 7) | Int(digit)
            }
            let footer = version == 4 && bytes[start + 5] & 0x10 != 0
            size += footer ? 20 : 10
            guard size <= bytes.count - start else { return nil }
            start += size
        }
        // Skip zero padding after metadata, but never search other containers
        // or later audio packets for a signature inside compressed data.
        let searchEnd = start + min(4096, bytes.count - start)
        while start < searchEnd && bytes[start] == 0 { start += 1 }
        guard bytes.count - start >= 4, bytes[start] == 0xff else { return nil }
        let header = bytes[start + 1]
        let version = (header >> 3) & 3
        guard header & 0xe6 == 0xe2, version != 1 else { return nil }
        let mpeg1 = version == 3
        let format = bytes[start + 2]
        let bitrate = Int(format >> 4)
        let rate = Int((format >> 2) & 3)
        guard bitrate > 0, bitrate < 15, rate < 3 else { return nil }
        let kbps = mpeg1
            ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320][bitrate]
            : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160][bitrate]
        let hz = [44_100, 48_000, 32_000][rate] >> (mpeg1 ? 0 : version == 2 ? 1 : 2)
        let frameSize = (mpeg1 ? 144_000 : 72_000) * kbps / hz + Int((format >> 1) & 1)
        let mono = bytes[start + 3] >> 6 == 3
        let tag = 4 + (mpeg1 ? (mono ? 17 : 32) : (mono ? 9 : 17))
        guard frameSize <= bytes.count - start, frameSize >= tag + 8 else { return nil }
        let frame = UnsafeRawBufferPointer(rebasing: bytes[start..<(start + frameSize)])
        let offset = start + frameSize
        if frameSize >= 62, frame[36..<40].elementsEqual("VBRI".utf8),
           frame[40] == 0, frame[41] == 1, frame[4..<36].allSatisfy({ $0 == 0 }) {
            return (offset, nil)
        }
        let name = frame[tag..<(tag + 4)]
        guard name.elementsEqual("Xing".utf8) || name.elementsEqual("Info".utf8),
              frame[4..<tag].allSatisfy({ $0 == 0 }) else { return nil }
        let edit = xingEdit(frame, tag: tag, mpeg1: mpeg1, protected: header & 1 == 0)
        return (offset, edit)
    }

    private static func xingEdit(_ frame: UnsafeRawBufferPointer, tag: Int, mpeg1: Bool, protected: Bool) -> Self? {
        let flags = frame[tag + 7]
        let hasCount = flags & 1 != 0
        var encoder = tag + 8 + (hasCount ? 4 : 0)
        if flags & 2 != 0 { encoder += 4 } // bytes
        if flags & 4 != 0 { encoder += 100 } // table of contents
        if flags & 8 != 0 { encoder += 4 } // quality
        guard encoder + 24 <= frame.count else { return nil }
        let id = frame[encoder..<(encoder + 4)]
        let lame = id.elementsEqual("LAME".utf8)
        guard lame || id.elementsEqual("Lavf".utf8) || id.elementsEqual("Lavc".utf8) else { return nil }
        if encoder + 36 <= frame.count, lame || protected {
            // CRC-16/ARC covers the MPEG header through the music CRC.
            var crc: UInt16 = 0
            for byte in frame.prefix(encoder + 34) {
                crc ^= UInt16(byte)
                for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xa001) }
            }
            let expected = frame.loadUnaligned(fromByteOffset: encoder + 34, as: UInt16.self)
            guard crc == UInt16(bigEndian: expected) else { return nil }
        }
        let trim = frame[(encoder + 21)..<(encoder + 24)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let delay = 529 + (trim >> 12)
        guard hasCount else { return .editList(delay: delay, keep: nil) }
        let padding = max(529, trim & 0xfff) - 529
        let count = UInt32(bigEndian: frame.loadUnaligned(fromByteOffset: tag + 8, as: UInt32.self))
        let frames = UInt64(count) * (mpeg1 ? 1152 : 576)
        guard frames > delay + padding else { return nil }
        return .editList(delay: delay, keep: frames - delay - padding)
    }

    /// The free-form tag takes precedence. Empty edits are skipped and multi-edit arrangements
    /// are left to the container decoder instead of trimming arbitrary portions of the audio.
    static func mp4(_ bytes: UnsafeRawBufferPointer, sampleRate: UInt32) -> Self? {
        guard bytes.count >= 12, bytes[4..<8].elementsEqual("ftyp".utf8),
              let movie = ISOBoxes(bytes).first("moov") else { return nil }
        // The first sound edit wins, unless any user-data box provides iTunSMPB.
        // A movie timescale can occur after the track that refers to it.
        var movieScale: UInt32 = 0
        var edit: (mediaTime: UInt64, duration: UInt64, scale: UInt32)?
        for (type, box) in movie {
            switch type {
            case "mvhd": movieScale = box.timescale ?? 0
            case "udta":
                if let tag = iTunes(userData: box) { return tag }
            case "trak" where edit == nil:
                guard let media = box.first("mdia"), let handler = media.first("hdlr")?.bytes,
                      handler.count >= 12, handler[8..<12].elementsEqual("soun".utf8),
                      let scale = media.first("mdhd")?.timescale,
                      let list = box.first("edts")?.first("elst")?.edit else { continue }
                edit = (list.mediaTime, list.duration, scale)
            default: continue
            }
        }
        guard let edit, edit.scale > 0, sampleRate > 0 else { return nil }
        let start = scaled(edit.mediaTime, rate: sampleRate, timescale: edit.scale)
        let keep = edit.duration > 0 && movieScale > 0
            ? scaled(edit.duration, rate: sampleRate, timescale: movieScale) : nil
        guard start != 0 || keep != nil else { return nil }
        return .editList(delay: start, keep: keep)
    }

    /// WebM Opus clips use OpusHead pre-skip. Matroska discard padding
    /// belongs to the player's timeline and does not shorten the raw clip.
    static func webmOpus(_ bytes: UnsafeRawBufferPointer) -> Self? {
        guard bytes.starts(with: [0x1a, 0x45, 0xdf, 0xa3]),
              let segment = MatroskaElements(bytes).first(0x18538067),
              let tracks = segment.first(0x1654ae6b) else { return nil }
        for (id, track) in tracks where id == 0xae {
            guard let kind = track.first(0x83)?.bytes, !kind.isEmpty, kind.count <= 8,
                  kind.reduce(UInt64(0), { $0 << 8 | UInt64($1) }) == 2 else { continue }
            guard track.first(0x86)?.bytes.elementsEqual("A_OPUS".utf8) == true,
                  let head = track.first(0x63a2)?.bytes, head.count >= 19,
                  head.starts(with: "OpusHead".utf8) else { return nil }
            let preSkip = UInt16(littleEndian: head.loadUnaligned(fromByteOffset: 10, as: UInt16.self))
            return .editList(delay: UInt64(preSkip), keep: nil)
        }
        return nil
    }

    private static func scaled(_ ticks: UInt64, rate: UInt32, timescale: UInt32) -> UInt64 {
        let scale = UInt64(timescale)
        let product = ticks.multipliedFullWidth(by: UInt64(rate))
        guard product.high < scale else { return .max }
        let (whole, remainder) = scale.dividingFullWidth(product)
        return remainder * 2 >= scale && whole < .max ? whole + 1 : whole
    }

    /// Some native codecs discard priming internally. If a decoded track already has the
    /// requested duration (plus at most the coded tail), avoid dropping the delay twice.
    func applyDecoded(to clip: AudioClip) -> AudioClip {
        let leading: UInt64
        let wanted: UInt64
        switch self {
        case .editList(let delay, let keep): leading = delay; wanted = keep ?? 0
        case .iTunes(let delay, _, let count): leading = delay; wanted = count
        }
        if wanted > 0, wanted <= clip.totalFrames, leading > clip.totalFrames - wanted {
            let trailing = clip.totalFrames - wanted
            let samples = trailing == 0 ? clip.samples : Array(clip.samples.prefix(Int(wanted) * Int(clip.channels)))
            return .init(rate: clip.sampleRate, channels: clip.channels, samples: samples,
                         leading: leading, trailing: trailing)
        }
        return apply(to: clip)
    }

    func apply(to clip: AudioClip) -> AudioClip {
        let total = clip.totalFrames
        let start: UInt64
        let end: UInt64
        switch self {
        case .iTunes(let delay, let padding, let count):
            guard delay < total else { return clip }
            start = delay
            if count > 0, count <= total - delay { end = delay + count }
            else if padding < total - delay { end = total - padding }
            else { return clip }
        case .editList(let delay, let keep):
            guard delay < total else { return clip }
            start = delay
            if let keep, keep > 0 { end = start + min(total - start, keep) }
            else { end = total }
        }
        guard start != 0 || end != total else { return clip }
        return (try? clip.slice(start..<end)) ?? clip
    }
}

/// Matroska IDs retain the variable-integer marker. Sizes drop it, with
/// all-ones indicating an unknown-length segment. Never scan codec payloads.
private struct MatroskaElements: Sequence, IteratorProtocol {
    let bytes: UnsafeRawBufferPointer
    private var position = 0

    init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    private mutating func vint(id: Bool) -> UInt64? {
        guard position < bytes.count else { return nil }
        let first = bytes[position]
        let width = first.leadingZeroBitCount + 1
        guard width <= (id ? 4 : 8), width <= bytes.count - position else { return nil }
        var result = UInt64(id ? first : first & (0xff >> width))
        for i in 1..<width { result = (result << 8) | UInt64(bytes[position + i]) }
        position += width
        return !id && result == (UInt64(1) << (width * 7)) - 1 ? .max : result
    }

    mutating func next() -> (UInt64, Self)? {
        guard let id = vint(id: true), let size = vint(id: false) else { return nil }
        let remaining = bytes.count - position
        let count: Int
        if size == .max && id == 0x18538067 { count = remaining }
        else if size <= UInt64(remaining) { count = Int(size) }
        else { return nil }
        let start = position
        position += count
        return (id, Self(UnsafeRawBufferPointer(rebasing: bytes[start..<position])))
    }

    func first(_ id: UInt64) -> Self? {
        for (key, item) in self where key == id { return item }
        return nil
    }
}

/// Bounded, nonrecursive parsing. A malformed size terminates only the current sibling list.
private struct ISOBoxes: Sequence, IteratorProtocol {
    let bytes: UnsafeRawBufferPointer
    private var position = 0

    init(_ data: UnsafeRawBufferPointer) { bytes = data }

    private func integer<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        T(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: T.self))
    }

    mutating func next() -> (String, ISOBoxes)? {
        let left = bytes.count - position
        guard left >= 8 else { return nil }
        let short = integer(UInt32.self, at: position)
        let header = short == 1 ? 16 : 8
        guard left >= header else { return nil }
        let length = short == 1 ? integer(UInt64.self, at: position + 8)
                                : (short == 0 ? UInt64(left) : UInt64(short))
        guard length >= UInt64(header), length <= UInt64(left) else { return nil }
        let id = String(decoding: bytes[(position + 4)..<(position + 8)], as: UTF8.self)
        let start = position + header
        position += Int(length)
        return (id, .init(.init(rebasing: bytes[start..<position])))
    }

    func first(_ name: String) -> ISOBoxes? { first(where: { $0.0 == name })?.1 }
    func dropping(_ count: Int) -> ISOBoxes? {
        guard bytes.count >= count else { return nil }
        return .init(.init(rebasing: bytes.dropFirst(count)))
    }

    var timescale: UInt32? {
        guard let version = bytes.first, version <= 1 else { return nil }
        let offset = version == 0 ? 12 : 20
        guard bytes.count >= offset + 4 else { return nil }
        return integer(UInt32.self, at: offset)
    }

    var edit: (mediaTime: UInt64, duration: UInt64)? {
        guard bytes.count >= 8, bytes[0] <= 1 else { return nil }
        let wide = bytes[0] == 1
        let stride = wide ? 20 : 12
        let count = integer(UInt32.self, at: 4)
        guard count > 0, UInt64(count) <= UInt64((bytes.count - 8) / stride) else { return nil }
        var single: (UInt64, UInt64)?
        for index in 0..<Int(count) {
            let base = 8 + index * stride
            let time = wide ? integer(Int64.self, at: base + 8) : Int64(integer(Int32.self, at: base + 4))
            if time < 0 { continue }
            guard integer(Int16.self, at: base + stride - 4) == 1, single == nil else { return nil }
            let duration = wide ? integer(UInt64.self, at: base) : UInt64(integer(UInt32.self, at: base))
            single = (UInt64(time), duration)
        }
        return single
    }
}
