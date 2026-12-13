import Foundation

/// RIFF PCM and IEEE float decoding, including extensible format GUIDs, odd-size padding, unknown
/// chunks, and extra bytes at the end of each frame. All integer reads permit unaligned storage.
internal enum AudioWavDecoder {
    static func isWav(_ bytes: UnsafeRawBufferPointer) -> Bool {
        bytes.count >= 12 && bytes[0..<4].elementsEqual("RIFF".utf8) && bytes[8..<12].elementsEqual("WAVE".utf8)
    }

    static func decode(_ bytes: UnsafeRawBufferPointer) throws -> AudioClip {
        guard isWav(bytes) else { throw AudioClipError.decode("Expected RIFF/WAVE") }
        func u16(_ p: Int) -> UInt16 {
            UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: p, as: UInt16.self))
        }
        func u32(_ p: Int) -> UInt32 {
            UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: p, as: UInt32.self))
        }
        struct Format {
            let channels: UInt16
            let rate: UInt32
            let stride: Int
            let bits: Int
            let floating: Bool
        }
        func format(_ range: Range<Int>) throws -> Format {
            guard range.count >= 16 else { throw AudioClipError.decode("Incomplete WAV format chunk") }
            let f = range.lowerBound
            var tag = u16(f)
            if tag == 0xFFFE {
                guard range.count >= 40 else { throw AudioClipError.decode("Truncated WAVE_FORMAT_EXTENSIBLE") }
                let suffix: [UInt8] = [0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113]
                guard bytes[(f + 26)..<(f + 40)].elementsEqual(suffix) else {
                    throw AudioClipError.unsupported("Unknown extensible WAV subtype")
                }
                tag = u16(f + 24)
            }
            let bits = Int(u16(f + 14))
            let floating = tag == 3
            guard (floating && [32, 64].contains(bits)) || (tag == 1 && [8, 16, 24, 32].contains(bits)) else {
                throw AudioClipError.unsupported("Unsupported WAV encoding or bit depth")
            }
            return Format(channels: u16(f + 2), rate: u32(f + 4), stride: Int(u16(f + 12)),
                          bits: bits, floating: floating)
        }

        // RIFF size bounds the search for chunk headers. A final chunk may extend past
        // a stale RIFF length, but its complete payload must be present in the input.
        let end = Int(min(UInt64(u32(4)) + 8, UInt64(bytes.count)))
        var cursor = 12
        var fmt: Format?
        var pcm: Range<Int>?
        while end - cursor >= 8 {
            let id = bytes[cursor..<(cursor + 4)]
            let count = UInt64(u32(cursor + 4))
            cursor += 8
            guard count <= UInt64(bytes.count - cursor) else { throw AudioClipError.decode("Truncated WAV chunk") }
            let range = cursor..<(cursor + Int(count))
            if id.elementsEqual("fmt ".utf8) {
                fmt = try format(range)
            } else if id.elementsEqual("data".utf8) {
                pcm = range
                if fmt != nil { break }
            }
            cursor = range.upperBound
            if !count.isMultiple(of: 2), cursor < end { cursor += 1 }
        }
        guard let fmt, let pcm else { throw AudioClipError.decode("Missing WAV format or data chunk") }
        let channels = fmt.channels
        let rate = fmt.rate
        try AudioClip.validateFormat(rate: rate, channels: channels)
        let stride = fmt.stride
        let bits = fmt.bits
        let floating = fmt.floating
        let width = bits / 8
        guard stride > 0, stride >= Int(channels) * width, pcm.count >= stride else {
            throw AudioClipError.decode("WAV data does not contain a complete aligned frame")
        }
        let frames = pcm.count / stride
        let (count, overflow) = frames.multipliedReportingOverflow(by: Int(channels))
        guard !overflow, count <= AudioClip.maxSamples else {
            throw AudioClipError.tooLarge("WAV PCM exceeds 256 MiB")
        }
        var samples = [Float]()
        samples.reserveCapacity(count)
        for index in 0..<frames {
            let frame = pcm.lowerBound + index * stride
            for channel in 0..<Int(channels) {
                let pos = frame + channel * width
                let value: Float
                switch bits {
                case 8: value = (Float(bytes[pos]) - 128) / 128
                case 16: value = Float(Int16(bitPattern: u16(pos))) / 32_768
                case 24:
                    let raw = UInt32(u16(pos)) << 8 | UInt32(bytes[pos + 2]) << 24
                    value = Float(Int32(bitPattern: raw) >> 8) / 8_388_608
                case 32 where floating: value = Float(bitPattern: u32(pos))
                case 32: value = Float(Int32(bitPattern: u32(pos))) / 2_147_483_648
                default:
                    let raw = bytes.loadUnaligned(fromByteOffset: pos, as: UInt64.self)
                    value = Float(Double(bitPattern: UInt64(littleEndian: raw)))
                }
                samples.append(value.isFinite ? value : 0)
            }
        }
        return .init(rate: rate, channels: channels, samples: samples)
    }
}
