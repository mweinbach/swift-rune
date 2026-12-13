import Foundation
import Testing
@testable import Rune
#if canImport(CRuneMedia) && os(Linux)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#endif

@Suite("Bounded PCM clips, WAV variants and container trimming")
struct AudioClipDecodeTests {
    @Test func validatesNormalizesAndSlicesInterleavedFrames() throws {
        let clip = try AudioClip.fromPcmF32(sampleRate: 44_100, channels: 2,
            samples: [.nan, .infinity, 1, -1, 0.5, -0.5, 0, 1])
        #expect(clip.totalFrames == 4)
        #expect(clip.duration == 4.0 / 44_100)
        #expect(clip.frame(0) == [0, 0])
        #expect(clip.frame(1) == [1, -1])
        #expect(clip.frame(4) == nil)
        let sliced = try clip.slice(1..<4).slice(1..<2)
        #expect(sliced.samples == [0.5, -0.5])
        #expect(sliced.trimmedLeadingFrames == 2)
        #expect(sliced.trimmedTrailingFrames == 1)
        #expect(throws: AudioClipError.self) { try clip.slice(1..<1) }
        #expect(throws: AudioClipError.self) { try clip.slice(0..<5) }
        #expect(throws: AudioClipError.self) { try AudioClip.fromPcmF32(sampleRate: 48_000, channels: 1, samples: []) }
        #expect(throws: AudioClipError.self) { try AudioClip.fromPcmI16(sampleRate: 0, channels: 1, samples: [0]) }
        #expect(throws: AudioClipError.self) { try AudioClip.fromPcmI16(sampleRate: 8_000, channels: 2, samples: [0]) }
        #expect(throws: AudioClipError.self) { try AudioClip.validate(rate: 8_000, channels: 1, count: AudioClip.maxSamples + 1) }
        let i16 = try AudioClip.fromPcmI16(sampleRate: 48_000, channels: 1, samples: [.min, 0, .max])
        #expect(i16.samples == [-1, 0, Float(32767) / 32768])
        var window = [Float](repeating: 0, count: 8)
        let count = try window.withUnsafeMutableBufferPointer { try clip.readWindow(startFrame: 2, into: $0) }
        #expect(count == 2)
        #expect(window == [0.5, -0.5, 0, 1, 0, 0, 0, 0])
    }

    private func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }

    private func wav(_ tag: UInt16, _ bits: UInt16, _ data: [UInt8],
                     extensible: Bool = false, stride: UInt16? = nil) -> [UInt8] {
        let align = stride ?? (bits / 8)
        var format = bytes(extensible ? 0xFFFE : tag) + bytes(UInt16(1)) + bytes(UInt32(48_000))
        format += bytes(UInt32(48_000) * UInt32(align)) + bytes(align) + bytes(bits)
        if extensible {
            format += bytes(UInt16(22)) + bytes(bits) + bytes(UInt32(0))
            format += bytes(UInt32(tag)) + [0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113]
        }
        var chunks = Array("WAVEJUNK".utf8) + bytes(UInt32(1)) + [255, 0]
        chunks += Array("fmt ".utf8) + bytes(UInt32(format.count)) + format
        chunks += Array("data".utf8) + bytes(UInt32(data.count)) + data
        return Array("RIFF".utf8) + bytes(UInt32(chunks.count)) + chunks
    }

    @Test func riffPcmAndExtensibleFloatDepths() throws {
        let u8 = try AudioClip.fromWavBytes(wav(1, 8, [0, 128, 192]))
        #expect(u8.samples == [-1, 0, 0.5])
        let i16 = try AudioClip.fromWavBytes(wav(1, 16, [0, 128, 77, 0, 64, 88], extensible: true, stride: 3))
        #expect(i16.samples == [-1, 0.5])
        let i24 = try AudioClip.fromWavBytes(wav(1, 24, [0, 0, 128, 0, 0, 64, 255, 255, 255]))
        #expect(i24.samples == [-1, 0.5, -1.0 / 8_388_608])
        let i32 = try AudioClip.fromWavBytes(wav(1, 32, bytes(Int32.min) + bytes(Int32(0x40000000))))
        #expect(i32.samples == [-1, 0.5])
        let f32 = try AudioClip.fromWavBytes(wav(3, 32, bytes(Float.nan.bitPattern) + bytes(Float(0.75).bitPattern), extensible: true))
        #expect(f32.samples == [0, 0.75])
        let f64 = try AudioClip.fromWavBytes(wav(3, 64, bytes(Double.infinity.bitPattern) + bytes(Double(-0.5).bitPattern)))
        #expect(f64.samples == [0, -0.5])
    }

    @Test func chunkOrderingAndDeclaredLength() throws {
        let original = wav(1, 16, [0, 64])
        func insertingChunk(_ chunk: [UInt8]) -> [UInt8] {
            var copy = original
            copy.insert(contentsOf: chunk, at: 12)
            copy.replaceSubrange(4..<8, with: bytes(UInt32(copy.count - 8)))
            return copy
        }

        // Every encountered format chunk is validated, even when a later one is usable.
        let shortFormat = Array("fmt ".utf8) + bytes(UInt32(2)) + [1, 0]
        #expect(throws: AudioClipError.self) { try AudioClip.fromWavBytes(insertingChunk(shortFormat)) }
        let unsupported = Array("fmt ".utf8) + bytes(UInt32(16)) + [UInt8](repeating: 0, count: 16)
        #expect(throws: AudioClipError.unsupported("Unsupported WAV encoding or bit depth")) {
            try AudioClip.fromWavBytes(insertingChunk(unsupported))
        }

        // Keep an early data chunk as a fallback but prefer the first data after the format.
        let early = Array("data".utf8) + bytes(UInt32(2)) + [0, 128]
        let both = insertingChunk(early)
        #expect(try AudioClip.fromWavBytes(both).samples == [0.5])
        #expect(try AudioClip.fromWavBytes(Array(both.dropLast(10))).samples == [-1])

        var staleSize = original
        staleSize.replaceSubrange(4..<8, with: bytes(UInt32(original.count - 10)))
        #expect(try AudioClip.fromWavBytes(staleSize).samples == [0.5])
        #expect(throws: AudioClipError.self) { try AudioClip.fromWavBytes(Array(staleSize.dropLast())) }
        staleSize.replaceSubrange(4..<8, with: bytes(UInt32(original.count - 11)))
        #expect(throws: AudioClipError.self) { try AudioClip.fromWavBytes(staleSize) }
    }

    @Test func malformedWaveAndPrefixesAreRejected() throws {
        let valid = wav(1, 16, [0, 0, 0, 0])
        for length in 0..<valid.count {
            #expect(throws: AudioClipError.self) { try AudioClip.fromWavBytes(Array(valid.prefix(length))) }
        }
        for invalid in [wav(1, 16, []), wav(1, 16, [0, 0], stride: 1),
                        wav(2, 16, [0, 0]), wav(2, 16, [0, 0], extensible: true), wav(3, 16, [0, 0])] {
            #expect(throws: AudioClipError.self) { try AudioClip.fromWavBytes(invalid) }
        }
    }

    @Test func trimMetadataPrefersITunesAndRejectsBogusRanges() throws {
        let meta = try #require(AudioContainerTrim.iTunes(" 00000000 00000002 00000003 0000000000000005 00000000"))
        #expect(AudioContainerTrim.iTunes("0 0 0 0") == nil)
        #expect(AudioContainerTrim.iTunes("not hex") == nil)
        let clip = try AudioClip.fromPcmF32(sampleRate: 48_000, channels: 1, samples: (0..<10).map(Float.init))
        let applied = meta.apply(to: clip)
        #expect(applied.samples == [2, 3, 4, 5, 6])
        #expect(applied.trimmedLeadingFrames == 2)
        #expect(applied.trimmedTrailingFrames == 3)
        #expect(AudioContainerTrim.editList(delay: 10, keep: 5).apply(to: clip).samples == clip.samples)
        #expect(AudioContainerTrim.iTunes(delay: .max, padding: .max, samples: .max).apply(to: clip).samples == clip.samples)
        let m4a = try Data(contentsOf: mediaFixtureURL("silence.m4a"))
        let edit = m4a.withUnsafeBytes { AudioContainerTrim.mp4($0, sampleRate: 22_050) }
        #expect(edit == .editList(delay: 1_024, keep: 22_050))
        for i in stride(from: 0, to: m4a.count, by: 13) {
            _ = m4a.prefix(i).withUnsafeBytes { AudioContainerTrim.mp4($0, sampleRate: 22_050) }
        }
    }

    private func xingHeader() -> [UInt8] {
        // A 128 kbit/s, 44.1 kHz stereo MPEG-1 Layer III frame.
        var frame = [UInt8](repeating: 0, count: 417)
        frame[0..<4] = [0xff, 0xfb, 0x90, 0x00]
        frame.replaceSubrange(36..<40, with: "Xing".utf8)
        frame[43] = 1 // frame count present
        frame[47] = 15
        frame.replaceSubrange(48..<52, with: "LAME".utf8)
        frame[69..<72] = [0x24, 0x04, 0xf5] // 576 encoder samples, 1269 padding
        frame[82..<84] = [0x6a, 0x78]
        return frame
    }

    @Test func mp3PrimingHonorsTagBoundariesCRCAndOptionalFields() {
        func parse(_ data: [UInt8]) -> AudioContainerTrim? {
            data.withUnsafeBytes(AudioContainerTrim.mp3)?.edit
        }
        let header = xingHeader()
        let edit = AudioContainerTrim.editList(delay: 1_105, keep: 15_435)
        #expect(parse(header) == edit)
        let id3: [UInt8] = [73, 68, 51, 4, 0, 0x10, 0, 0, 1, 0] + [UInt8](repeating: 0, count: 138)
        let tagged = id3 + header
        #expect(parse(tagged) == edit)
        #expect(tagged.withUnsafeBytes(AudioContainerTrim.mp3)?.payloadOffset == tagged.count)
        var badSize = tagged
        badSize[6] = 0x80
        #expect(badSize.withUnsafeBytes(AudioContainerTrim.mp3) == nil)
        var vbri = header
        vbri.replaceSubrange(36..<40, with: "VBRI".utf8)
        vbri[41] = 1
        #expect(vbri.withUnsafeBytes(AudioContainerTrim.mp3)?.payloadOffset == vbri.count)
        #expect(parse(vbri) == nil)
        for i in 0..<tagged.count { #expect(parse(Array(tagged.prefix(i))) == nil) }
        for offset in [0, 1, 2, 4, 36, 43, 48, 69, 82] {
            var invalid = header
            invalid[offset] ^= 1
            #expect(parse(invalid) == nil)
        }

        // A mono 64 kbit/s MPEG-2 frame at 22.05 kHz. All four optional
        // Xing fields are present. Lavc uses no tag CRC for this frame.
        var mono = [UInt8](repeating: 0, count: 208)
        mono[0..<4] = [0xff, 0xf3, 0x80, 0xc0]
        mono.replaceSubrange(13..<17, with: "Info".utf8)
        mono[20] = 15
        mono[24] = 16
        mono.replaceSubrange(133..<137, with: "Lavc".utf8)
        mono[154..<157] = [0x24, 0x03, 0x9a]
        #expect(parse(mono) == .editList(delay: 1_105, keep: 7_718))
        mono[24] = 1
        #expect(parse(mono) == nil)
        mono[20] = 0
        mono.replaceSubrange(21..<25, with: "Lavf".utf8)
        mono[42..<45] = [0x24, 0, 0]
        #expect(parse(mono) == .editList(delay: 1_105, keep: nil))
    }

    #if canImport(CRuneMedia) && os(Linux)
    @Test func mp3DecoderReportsTheTrimEvenIfTheBackendSupportsGaplessPlayback() throws {
        var silent = [UInt8](repeating: 0, count: 417)
        silent[0..<4] = [0xff, 0xfb, 0x90, 0x00]
        var track = xingHeader()
        for _ in 0..<15 { track += silent }
        let raw = try AudioClip.decode(track, trim: .none)
        try #require(raw.sampleRate == 44_100 && raw.channels == 2 && raw.totalFrames == 17_280)
        #expect(raw.samples.allSatisfy { $0 == 0 })
        #expect(raw.trimmedLeadingFrames == 0 && raw.trimmedTrailingFrames == 0)
        let trimmed = try AudioClip.decode(track)
        #expect(trimmed.totalFrames == 15_435)
        #expect(trimmed.trimmedLeadingFrames == 1_105 && trimmed.trimmedTrailingFrames == 740)
    }
    #endif

    @Test func freeFormMetadataScansAllUserDataAndValidatesUTF8() {
        func box(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            var data = bytes(UInt32(payload.count + 8).byteSwapped)
            data += id.utf8
            data += payload
            return data
        }
        func tag(_ body: [UInt8]) -> [UInt8] {
            let name = box("name", [0, 0, 0, 0] + Array("ITunsmpB".utf8))
            let data = box("data", [UInt8](repeating: 0, count: 8) + body)
            let list = box("ilst", box("----", name + data))
            return box("udta", box("meta", [0, 0, 0, 0] + list))
        }
        let invalid = tag(Array("0 1 0 2 ".utf8) + [0xFF])
        let valid = tag([UInt8](repeating: 32, count: 4_096) + Array("0\u{00A0}a\u{2003}b +C".utf8))
        let ftyp = box("ftyp", Array("isom".utf8))
        func read(_ metadata: [UInt8]) -> AudioContainerTrim? {
            (ftyp + box("moov", metadata)).withUnsafeBytes { AudioContainerTrim.mp4($0, sampleRate: 48_000) }
        }
        #expect(read(invalid) == nil)
        #expect(read(invalid + valid) == .iTunes(delay: 10, padding: 11, samples: 12))
        #expect(AudioContainerTrim.iTunes("-0 0 1 2") == nil)
        #expect(AudioContainerTrim.iTunes("0 + 0 1 2") == nil)
        #expect(AudioContainerTrim.iTunes("0 10000000000000000 1 1") == nil)
        #expect(AudioContainerTrim.iTunes("0 ffffffffffffffff 0 1") == .iTunes(delay: .max, padding: 0, samples: 1))
    }

    @Test func portableWavFixture() throws {
        let data = try Data(contentsOf: mediaFixtureURL("silence.wav"))
        let clip = try AudioClip.decode(data)
        #expect(clip.sampleRate == 8_000)
        #expect(clip.channels == 1)
        #expect(clip.totalFrames == 4_000)
        #expect(clip.trimmedLeadingFrames == 0)
        #expect(clip.trimmedTrailingFrames == 0)
    }

    @Test func webmOpusReadsOnlyTheSelectedAudioTrack() throws {
        let source = try Data(contentsOf: mediaFixtureURL("sine-opus.webm"))
        #expect(source.withUnsafeBytes(AudioContainerTrim.webmOpus) == .editList(delay: 312, keep: nil))
        let header = Array("OpusHead".utf8) + [1, 1, 48, 1] + [UInt8](repeating: 0, count: 7)
        func field(_ id: [UInt8], _ value: [UInt8]) -> [UInt8] { id + [0x80 | UInt8(value.count)] + value }
        func track(_ type: UInt8, _ name: String) -> [UInt8] {
            let kind = field([0x83], [type])
            let codec = field([0x86], Array(name.utf8))
            return field([0xae], kind + codec + field([0x63, 0xa2], header))
        }
        // Empty EBML header, then a segment of unknown length.
        let start: [UInt8] = [0x1a, 0x45, 0xdf, 0xa3, 0x80, 0x18, 0x53, 0x80, 0x67, 0xff]
        let tracks: [UInt8] = [0x16, 0x54, 0xae, 0x6b]
        let opus = track(2, "A_OPUS")
        let valid = start + field(tracks, track(1, "V_VP9") + opus)
        #expect(valid.withUnsafeBytes(AudioContainerTrim.webmOpus) == .editList(delay: 304, keep: nil))
        for end in 0..<valid.count {
            #expect(valid[..<end].withUnsafeBytes(AudioContainerTrim.webmOpus) == nil)
        }
        for invalid in [
            start + field(tracks, track(2, "A_VORBIS") + opus),
            start + field(tracks, track(1, "V_VP9")),
            start + tracks + [0], start + tracks + [255],
            start + tracks + [1, 255, 255, 255, 255, 255, 255, 254]
        ] {
            #expect(invalid.withUnsafeBytes(AudioContainerTrim.webmOpus) == nil)
        }
    }

    #if (OggAudio && canImport(CRuneForeignAudio)) || (canImport(CRuneMedia) && os(Linux))
    private func opusFixture(rate: UInt32 = 48_000, gain: Int16 = 0) throws -> Data {
        var encoded = try Data(contentsOf: mediaFixtureURL("sine-opus.ogg"))
        // Only the first page changes. Rebuild its CRC while preserving every audio byte.
        try #require(encoded.count >= 47 && encoded[26] == 1 && encoded[27] == 19)
        try #require(encoded[28..<36].elementsEqual("OpusHead".utf8))
        encoded.replaceSubrange(40..<44, with: bytes(rate))
        encoded.replaceSubrange(44..<46, with: bytes(gain))
        encoded.replaceSubrange(22..<26, with: bytes(UInt32(0)))
        var crc: UInt32 = 0
        for byte in encoded.prefix(47) {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 { crc = (crc << 1) ^ (crc >> 31 == 0 ? 0 : 0x04c1_1db7) }
        }
        encoded.replaceSubrange(22..<26, with: bytes(crc))
        return encoded
    }

    @Test func opusInputRateMetadataDoesNotChangeThe48kHzTimeline() throws {
        let reference = try AudioClip.fromFile(mediaFixtureURL("sine-opus.ogg"))
        for rate: UInt32 in [8_000, 24_000, 44_100] {
            let encoded = try opusFixture(rate: rate)
            let decoded = try AudioClip.decode(encoded)
            #expect(decoded.sampleRate == 48_000 && decoded.totalFrames == 24_000)
            #expect(decoded.trimmedLeadingFrames == 312 && decoded.trimmedTrailingFrames == 648)
            #expect(decoded.samples.elementsEqual(reference.samples))
            let raw = try AudioClip.decode(encoded, trim: .none)
            #expect(raw.sampleRate == 48_000 && raw.totalFrames == 24_960)
        }
    }

    @Test func opusGainUsesSignedQ8DecibelsAndClampsAtFullScale() throws {
        let quiet = try AudioClip.decode(opusFixture(gain: -3 * 256))
        let loud = try AudioClip.decode(opusFixture(gain: 24 * 256), trim: .none)
        #expect(abs((quiet.samples.max() ?? 0) - 0.09796) < 0.0002)
        #expect((loud.samples.max() ?? 0) > 0.999)
        #expect(loud.samples.allSatisfy { (-1...1).contains($0) })
    }

    @Test func directClipsRespectContainerPrimingAndPadding() throws {
        // The Ogg Opus granule includes pre-skip and discard padding.
        // WebM's timeline uses OpusHead pre-skip alone. This Vorbis file
        // ends on its first audio page, with no previous granule for padding.
        for (name, rate, channels, frames, leading, trailing): (String, UInt32, UInt16, UInt64, UInt64, UInt64) in [
            ("sine-vorbis.ogg", 22_050, 2, 11_264, 0, 0),
            ("sine-opus.ogg", 48_000, 1, 24_000, 312, 648),
            ("sine-opus.webm", 48_000, 1, 24_648, 312, 0)
        ] {
            let url = mediaFixtureURL(name)
            let decoded = try AudioClip.decode(Data(contentsOf: url))
            let raw = try AudioClip.fromFile(url, trim: .none)
            #expect(decoded.sampleRate == rate && decoded.channels == channels)
            #expect(decoded.totalFrames == frames)
            #expect(decoded.trimmedLeadingFrames == leading)
            #expect(decoded.trimmedTrailingFrames == trailing)
            #expect(raw.trimmedLeadingFrames == 0 && raw.trimmedTrailingFrames == 0)
            try #require(raw.totalFrames == frames + leading + trailing && raw.channels == channels)
            let start = Int(leading) * Int(channels)
            let end = raw.samples.count - Int(trailing) * Int(channels)
            #expect(decoded.samples.elementsEqual(raw.samples[start..<end]))
            #if OggAudio && canImport(CRuneForeignAudio)
            #expect(decoded.samples.contains { ($0 * 32_768).rounded() != $0 * 32_768 })
            #endif
        }
        #if OggAudio && canImport(CRuneForeignAudio)
        for data in [Data("OggS".utf8), Data([0x1a, 0x45, 0xdf, 0xa3])] {
            #expect(throws: AudioClipError.self) { try AudioClip.decode(data) }
        }
        #endif
    }
    #endif

    #if canImport(CRuneMedia) && os(Linux)
    @Test func missingAudioPluginsReportAnActionableUnsupportedError() async {
        // Isolate GStreamer's process-wide registry from the user's codecs
        // and other suites. No plugin should be loaded in this subprocess.
        await #expect(processExitsWith: .success) {
            let registry = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: registry) }
            try #require(setenv("GST_REGISTRY_1_0", registry.path, 1) == 0)
            try #require(setenv("GST_PLUGIN_SYSTEM_PATH_1_0", "", 1) == 0)
            try #require(setenv("GST_PLUGIN_PATH_1_0", "", 1) == 0)
            do {
                _ = try AudioClip.fromFile(mediaFixtureURL("sine-aac.m4a"))
                Issue.record("Decoded AAC without a registered decoder")
            } catch AudioClipError.unsupported(let message) {
                try #require(message.contains("GStreamer") && message.contains("gst-plugins-base"))
            }
        }
    }

    @Test func monoAACKeepsTheEncodedPrimingSamplesBeforeApplyingEdits() throws {
        // 80 ms of a 731 Hz sine at 48 kHz, encoded as 80 kb/s mono AAC-LC.
        // The first access unit contains measurable low-amplitude samples.
        let url = mediaFixtureURL("sine-aac.m4a")
        let raw = try AudioClip.fromFile(url, trim: .none)
        let trimmed = try AudioClip.fromFile(url)
        try #require(raw.channels == 1 && raw.totalFrames == 5_120)
        try #require(trimmed.channels == 1 && trimmed.totalFrames == 3_840)
        #expect(raw.sampleRate == 48_000 && trimmed.sampleRate == 48_000)
        #expect(raw.trimmedLeadingFrames == 0 && raw.trimmedTrailingFrames == 0)
        #expect(trimmed.trimmedLeadingFrames == 1_024 && trimmed.trimmedTrailingFrames == 256)
        let peak = raw.samples.prefix(1_024).reduce(Float(0)) { max($0, abs($1)) }
        #expect(peak > 0.0001 && peak < 0.005)
        // Allow native AAC decoder rounding and noise substitution. A
        // missing priming block shifts the entire waveform by 1,024 frames.
        let reference: [(Int, Float)] = [
            (0, 0.002218), (256, -0.074112), (512, -0.119709),
            (768, -0.116141), (1_024, -0.070360), (2_048, 0.114641)
        ]
        for (index, expected) in reference {
            #expect(abs(trimmed.samples[index] - expected) < 0.002)
            #expect(abs(raw.samples[index + 1_024] - expected) < 0.002)
        }
    }

    @Test func compressedFixtureTimelines() throws {
        let opus = try AudioClip.fromFile(mediaFixtureURL("sine-opus.ogg"))
        let raw = try AudioClip.fromFile(mediaFixtureURL("sine-opus.ogg"), trim: .none)
        #expect(opus.sampleRate == 48_000)
        #expect(opus.channels == 1)
        #expect(opus.totalFrames == 24_000)
        #expect(opus.trimmedLeadingFrames > 0)
        #expect(opus.trimmedTrailingFrames > 0)
        #expect(raw.totalFrames == opus.totalFrames + opus.trimmedLeadingFrames + opus.trimmedTrailingFrames)
        #expect(raw.trimmedLeadingFrames == 0)
        #expect(raw.trimmedTrailingFrames == 0)
        let vorbis = try AudioClip.fromFile(mediaFixtureURL("sine-vorbis.ogg"))
        #expect(vorbis.channels == 2)
        #expect(vorbis.sampleRate == 22_050)
        #expect(abs(vorbis.duration - 0.5) < 0.03)
        let webm = try AudioClip.fromFile(mediaFixtureURL("sine-opus.webm"))
        #expect(webm.channels == 1)
        #expect(webm.sampleRate == 48_000)
        #expect(abs(webm.duration - 0.5) < 0.03)
        let m4a = try AudioClip.fromFile(mediaFixtureURL("silence.m4a"))
        #expect(m4a.sampleRate == 22_050)
        #expect(m4a.channels == 1)
        #expect(m4a.totalFrames == 22_050)
        #expect(m4a.trimmedLeadingFrames == 1_024)
        #expect(m4a.trimmedTrailingFrames == 478)
        let untrimmed = try AudioClip.fromFile(mediaFixtureURL("silence.m4a"), trim: .none)
        #expect(untrimmed.totalFrames > m4a.totalFrames)
        #expect(untrimmed.totalFrames == 23_552)
        #expect(untrimmed.trimmedLeadingFrames == 0)
    }
    #endif
}
