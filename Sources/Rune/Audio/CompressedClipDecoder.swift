import Foundation
#if canImport(CRuneMedia)
import CRuneMedia
#elseif canImport(AVFoundation)
import AVFoundation
#endif
#if OggAudio && canImport(CRuneForeignAudio)
import CRuneForeignAudio
#endif

/// PCM is collected incrementally. Validate the negotiated format and size of every block before
/// extending the array so a large container cannot force an unbounded decoded allocation.
internal enum CompressedClipDecoder {
    private final class Collector {
        var rate: UInt32 = 0
        var channels: UInt16 = 0
        var samples: [Float] = []
        var failure: AudioClipError?
        let opus: Bool

        init(opus: Bool = false) { self.opus = opus }

        static func collect(_ context: UnsafeMutableRawPointer?, rate: UInt32, channels: UInt32,
                            pcm: UnsafeRawPointer?, length: Int) -> Int32 {
            guard let context, let pcm, length > 0 else { return 0 }
            let sink = Unmanaged<Collector>.fromOpaque(context).takeUnretainedValue()
            do {
                try sink.append(.init(start: pcm, count: length), rate: rate, channels: channels)
                return 1
            } catch {
                sink.failure = error as? AudioClipError ?? .decode(String(describing: error))
                return 0
            }
        }

        func append(_ bytes: UnsafeRawBufferPointer, rate: UInt32, channels: UInt32) throws {
            guard let ch = UInt16(exactly: channels), ch > 0, bytes.count.isMultiple(of: Int(ch) * 4) else {
                throw AudioClipError.decode("Invalid interleaved PCM block")
            }
            let n = bytes.count / 4
            try AudioClip.validate(rate: rate, channels: ch, count: n)
            guard self.rate == 0 || (self.rate == rate && self.channels == ch) else {
                throw AudioClipError.decode("Audio format changed midstream")
            }
            guard n <= AudioClip.maxSamples - samples.count else { throw AudioClipError.tooLarge("PCM exceeds 256 MiB") }
            self.rate = rate
            self.channels = ch
            for i in 0..<n {
                let word = bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                let sample = Float(bitPattern: UInt32(littleEndian: word))
                // Opus output gain can drive a floating-point decoder past
                // full scale. Leave other floating-point PCM formats intact.
                let finite = sample.isFinite ? sample : 0
                samples.append(opus ? min(1, max(-1, finite)) : finite)
            }
        }

        func finish() throws -> AudioClip {
            guard !samples.isEmpty else { throw AudioClipError.decode("No audio samples in asset") }
            return .init(rate: rate, channels: channels, samples: samples)
        }
    }

    static func decode(_ data: UnsafeRawBufferPointer, extensionHint: String?, trim: AudioTrim) throws -> AudioClip {
        guard !data.isEmpty else { throw AudioClipError.decode("Empty audio asset") }
        #if OggAudio && canImport(CRuneForeignAudio)
        if ForeignAudioWave.sniff(data) {
            return try decodeForeign(data, trim: trim)
        }
        #endif
        #if canImport(CRuneMedia) || canImport(AVFoundation)
        // A Xing, Info or VBRI frame carries no audio. Some native decoders
        // emit a full block of silence for it. Start at the first audio frame.
        let mp3 = AudioContainerTrim.mp3(data)
        let payload = UnsafeRawBufferPointer(rebasing: data.dropFirst(mp3?.payloadOffset ?? 0))
        guard !payload.isEmpty else { throw AudioClipError.decode("No MPEG audio packets") }
        #endif
        #if canImport(CRuneMedia) && (os(Linux) || os(Windows))
        #if os(Linux)
        // The GStreamer raw path bypasses decoder clipping for both Ogg and Matroska.
        let ogg = oggTrim(data, includeVorbis: true)
        let gapless = ogg?.edit ?? AudioContainerTrim.webmOpus(data)
        let collector = Collector(opus: ogg?.opus ?? (gapless != nil))
        #else
        let gapless = oggTrim(data, includeVorbis: false)?.edit
        let collector = Collector(opus: gapless != nil)
        #endif
        let mp4 = data.count >= 12 && data[4..<8].elementsEqual("ftyp".utf8)
        // Ask the backend for raw samples when Swift has exact priming and edit information.
        let raw = trim == .none || gapless != nil || mp4 || mp3 != nil
        var error = [CChar](repeating: 0, count: 512)
        let capacity = error.count
        let success = rune_clip_decode(payload.baseAddress?.assumingMemoryBound(to: UInt8.self), payload.count,
            raw ? 1 : 0, { context, rate, channels, pcm, length in
                Collector.collect(context, rate: rate, channels: channels, pcm: pcm, length: length)
            }, Unmanaged.passUnretained(collector).toOpaque(), &error, capacity)
        if let failure = collector.failure { throw failure }
        guard success == 1 else {
            let detail = error.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            if success < 0 { throw AudioClipError.unsupported(detail) }
            throw AudioClipError.decode(detail)
        }
        let decoded = try collector.finish()
        if trim == .auto, let gapless { return gapless.applyDecoded(to: decoded) }
        #elseif canImport(AVFoundation)
        let decoded = try decodeApple(payload, hint: mp3 == nil ? extensionHint : "mp3")
        #else
        throw AudioClipError.unsupported("Compressed audio requires a platform audio decoder")
        #endif
        #if canImport(CRuneMedia) || canImport(AVFoundation)
        if trim == .auto, let metadata = mp3?.edit ?? AudioContainerTrim.mp4(data, sampleRate: decoded.sampleRate) {
            return metadata.applyDecoded(to: decoded)
        }
        return decoded
        #endif
    }

    #if OggAudio && canImport(CRuneForeignAudio)
    /// Direct clips retain float precision. The player path separately streams
    /// signed 16-bit samples into a temporary AVFoundation asset.
    private static func decodeForeign(_ data: UnsafeRawBufferPointer, trim: AudioTrim) throws -> AudioClip {
        let ogg = oggTrim(data, includeVorbis: true)
        let collector = Collector(opus: ogg?.opus ?? (AudioContainerTrim.webmOpus(data) != nil))
        var error = [CChar](repeating: 0, count: 512)
        let capacity = error.count
        var preSkip: UInt16 = 0
        let success = rune_foreign_audio_decode_clip(
            data.baseAddress?.assumingMemoryBound(to: UInt8.self), data.count,
            { context, rate, channels, pcm, count in
                guard count > 0, count <= AudioClip.maxSamples else { return 0 }
                return Collector.collect(context, rate: rate, channels: channels, pcm: pcm,
                                         length: count * MemoryLayout<Float>.stride)
            }, Unmanaged.passUnretained(collector).toOpaque(), &preSkip, &error, capacity
        )
        if let failure = collector.failure { throw failure }
        guard success == 1 else {
            throw AudioClipError.decode(error.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
        }
        let decoded = try collector.finish()
        guard trim == .auto else { return decoded }
        guard UInt64(preSkip) < decoded.totalFrames else {
            throw AudioClipError.decode("No audio samples after Opus pre-skip")
        }
        let metadata = ogg?.edit ?? .editList(delay: UInt64(preSkip), keep: nil)
        return metadata.apply(to: decoded)
    }
    #endif

    /// Ogg Opus granules include pre-skip. Vorbis end padding can only
    /// be inferred if the preceding audio page provided a timestamp.
    private static func oggTrim(_ data: UnsafeRawBufferPointer, includeVorbis: Bool)
        -> (edit: AudioContainerTrim, opus: Bool)? {
        var cursor = 0
        var serial: UInt32?
        var delay: UInt64 = 0
        var vorbis = false
        var timedPage = false
        while data.count - cursor >= 27 {
            guard data[cursor..<(cursor + 4)].elementsEqual("OggS".utf8), data[cursor + 4] == 0 else { return nil }
            let stream = data.loadUnaligned(fromByteOffset: cursor + 14, as: UInt32.self)
            let segments = Int(data[cursor + 26])
            guard segments <= data.count - cursor - 27 else { return nil }
            let payload = cursor + 27 + segments
            let size = data[(cursor + 27)..<payload].reduce(0) { $0 + Int($1) }
            guard size <= data.count - payload else { return nil }
            if serial == nil {
                if size >= 19, data[payload..<(payload + 8)].elementsEqual("OpusHead".utf8) {
                    delay = UInt64(UInt16(littleEndian: data.loadUnaligned(fromByteOffset: payload + 10, as: UInt16.self)))
                } else if includeVorbis, size >= 7, data[payload] == 1,
                          data[(payload + 1)..<(payload + 7)].elementsEqual("vorbis".utf8) {
                    vorbis = true
                } else { return nil }
                serial = stream
            }
            if stream == serial {
                let end = UInt64(littleEndian: data.loadUnaligned(fromByteOffset: cursor + 6, as: UInt64.self))
                if data[cursor + 5] & 4 != 0 {
                    if vorbis && !timedPage { return (.editList(delay: 0, keep: nil), false) }
                    guard end != .max, end > delay else { return nil }
                    return (.editList(delay: delay, keep: end - delay), !vorbis)
                }
                if end > 0 && end != .max { timedPage = true }
            }
            cursor = payload + size
        }
        return nil
    }

    #if canImport(AVFoundation)
    private static func decodeApple(_ bytes: UnsafeRawBufferPointer, hint: String?) throws -> AudioClip {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let ext = (hint ?? "").lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(16)
        let url = directory.appendingPathComponent(ext.isEmpty ? "clip" : "clip.\(ext)")
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: directory) }
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes.baseAddress!),
                            count: bytes.count, deallocator: .none)
            try data.write(to: url, options: .withoutOverwriting)
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
            let format = file.processingFormat
            guard let rate = UInt32(exactly: format.sampleRate), (1...8).contains(format.channelCount),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192) else {
                throw AudioClipError.invalidFormat("Unsupported audio stream format")
            }
            let collector = Collector()
            while true {
                try file.read(into: buffer, frameCount: buffer.frameCapacity)
                guard buffer.frameLength > 0, let input = buffer.floatChannelData else { break }
                let count = Int(buffer.frameLength) * Int(format.channelCount) * MemoryLayout<Float>.size
                try collector.append(.init(start: input[0], count: count), rate: rate, channels: format.channelCount)
            }
            return try collector.finish()
        } catch let error as AudioClipError {
            throw error
        } catch {
            throw AudioClipError.decode(String(describing: error))
        }
    }
    #endif
}
