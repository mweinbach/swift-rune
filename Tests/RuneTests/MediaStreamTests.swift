import Foundation
import Testing
@testable import Rune
#if canImport(AVFoundation) && !os(watchOS)
@preconcurrency import AVFoundation
#endif

@Suite("In-memory media byte streams")
struct MediaStreamTests {
    @Test func identityAndRanges() throws {
        let bytes = Data([0, 1, 2, 3, 4])[1...]
        let stream = MediaStream.fromBytes(bytes, mime: "video/quicktime", ext: " .MP4 ")
        let source = MediaSource.stream(stream)
        #expect(source == .stream(stream))
        #expect(source != .stream(.fromBytes(bytes, mime: stream.mime, ext: stream.ext)))
        #expect(source.locationURL.scheme == "rune-stream")
        #expect(!source.isFile)
        #expect(Player.extensionFromLastSegment(of: source) == "mp4")
        #expect(stream.contentType == "public.mpeg-4")
        #expect(stream.length == 4)
        var destination = [UInt8](repeating: 0, count: 3)
        let count = try destination.withUnsafeMutableBytes { try stream.read(at: 2, into: $0) }
        #expect(count == 2)
        #expect(destination == [3, 4, 0])
        let eof = try destination.withUnsafeMutableBytes { try stream.read(at: .max, into: $0) }
        #expect(eof == 0)
        let unknown = MediaStream.fromBytes([], mime: "video/quicktime; codecs=h264", ext: "../other")
        #expect(unknown.isEmpty)
        #expect(unknown.contentType == "com.apple.quicktime-movie")
        #expect(unknown.url.host?.hasSuffix(".bin") == true)
    }

    @Test func containerHintsPreferKnownExtensionsThenMIME() {
        let formats = [
            "mp4 m4v mp4v": "public.mpeg-4", "mov qt": "com.apple.quicktime-movie",
            "mp3 mp2 mpga": "public.mp3", "wav wave": "com.microsoft.waveform-audio",
            "m4a m4b m4p": "public.mpeg-4-audio", "aac": "public.aac-audio",
            "aif aiff aifc": "public.aiff-audio", "flac": "org.xiph.flac",
            "caf": "com.apple.coreaudio-format", "3gp 3gpp": "public.3gpp", "3g2 3gp2": "public.3gpp2"
        ]
        for (extensions, type) in formats {
            for ext in extensions.split(separator: " ") {
                let mime = type == "public.mp3" ? "video/mp4" : "audio/mp3"
                #expect(MediaStream.fromBytes([], mime: mime, ext: ext.uppercased()).contentType == type)
            }
        }
        let mimes = [
            " Video/MP4 ; codecs=h264": "public.mpeg-4", "audio/m4a": "public.mpeg-4-audio",
            "audio/mpeg": "public.mp3", "audio/x-wav": "com.microsoft.waveform-audio",
            "audio/x-aiff": "public.aiff-audio", "audio/x-flac": "org.xiph.flac",
            "audio/aac": "public.aac-audio", "application/x-other": "public.data",
        ]
        for (mime, type) in mimes {
            #expect(MediaStream.fromBytes([], mime: mime, ext: "bin").contentType == type)
        }
    }

    #if !os(WASI)
    @Test func appleReadersValidatePathsAndHeadersBeforeOpeningAssets() throws {
        let file = mediaFixtureURL("rgbw.mp4")
        try MediaSource.file(file).validateAppleAsset(headers: [])
        try MediaSource.url(file).validateAppleAsset(headers: [])
        let remote = URL(string: "https://example.test/movie.mp4")!
        try MediaSource.url(remote).validateAppleAsset(headers: [("Authorization", "private")])
        #expect(throws: NativeSurfaceError.self) {
            try MediaSource.file(remote).validateAppleAsset(headers: [])
        }
        for entry in [("", "private"), ("Bad:Name", "private"), ("X-Key", "a\r\nsecret")] {
            #expect(throws: NativeSurfaceError.self) {
                try MediaSource.url(remote).validateAppleAsset(headers: [entry])
            }
        }
        #expect(throws: NativeSurfaceError.self) {
            try MediaSource.url(URL(string: "file://server/share/movie.mp4")!)
                .validateAppleAsset(headers: [], allowMissing: true)
        }
        let parent = file.deletingLastPathComponent()
        #expect(throws: NativeSurfaceError.self) { try MediaSource.file(parent).validateAppleAsset(headers: []) }
        let missing = MediaSource.file(parent.appendingPathComponent("missing-\(UUID().uuidString).mp4"))
        try missing.validateAppleAsset(headers: [], allowMissing: true)
        #expect(throws: NativeSurfaceError.self) { try missing.validateAppleAsset(headers: []) }
    }
    #endif

    @Test func chunkedShortReads() throws {
        struct Sparse: ByteStream {
            let length = UInt64.max
            let mime = "video/mp4"
            let ext = "mp4"
            func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Int {
                let count = min(2, destination.count)
                for i in 0..<count { destination[i] = UInt8(truncatingIfNeeded: offset + UInt64(i)) }
                return count
            }
        }
        let stream = MediaStream(Sparse())
        var chunks: [[UInt8]] = []
        try stream.forEachChunk(from: .max - 5, count: 100) { chunks.append(Array($0)) }
        #expect(chunks == [[250, 251], [252, 253], [254]])
        let big = MediaStream.fromBytes(Data(count: 256 * 1024 + 1), mime: "video/mp4", ext: "mp4")
        var sizes: [Int] = []
        try big.forEachChunk { sizes.append($0.count) }
        #expect(sizes == [131_072, 131_072, 1])
    }

    @Test func invalidReadCountsFail() {
        struct Broken: ByteStream {
            let length: UInt64 = 4
            let mime = "video/mp4"
            let ext = "mp4"
            let count: Int
            func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Int { count }
        }
        for count in [-1, 0, 5] {
            #expect(throws: CocoaError.self) {
                try MediaStream(Broken(count: count)).forEachChunk { _ in Issue.record("Unexpected chunk") }
            }
        }
    }

    @Test func webCreatesPlayableSource() throws {
        let stream = MediaStream.fromBytes([1, 2, 3], mime: "video/mp4", ext: "mp4")
        let clip = WebVideoClip(id: 3, source: .stream(stream), kind: .video, rvfcSupported: true)
        #expect(clip.created())
        _ = clip.drive(now: 0)
        guard case .create(_, _, _, let url, _, _) = clip.takeCommands().first else {
            Issue.record("Missing media element")
            return
        }
        #expect(url == "data:video/mp4;base64,AQID")
        let invalid = WebVideoClip(id: 4, source: .stream(stream), headers: [("Authorization", "private")],
                                   kind: .video, rvfcSupported: false)
        #expect(!invalid.created())
    }

    @Test func mediaFoundationMatchesDisplayTransfer() {
        for matrix in [SurfaceMatrix.bt601, .bt709] {
            let color = WindowsVideoState.mfPictureColor(matrix: matrix)
            #expect(color.matrix == matrix)
            #expect(color.transfer == .srgb)
        }
    }

    #if (canImport(AVFoundation) && !os(watchOS)) || canImport(CRuneMedia)
    /// Move the video samples beyond the metadata probe's read-ahead. The two MP4 "free"
    /// boxes occupy 5 MiB of address space without allocating their payloads.
    private final class PaddedMP4: ByteStream, @unchecked Sendable {
        let length: UInt64
        let mime = "video/mp4"
        let ext = "mp4"
        private let segments: [(start: Int, bytes: [UInt8])]
        private let media: Range<Int>
        private let lock = NSLock()
        private var largestRequest = 0
        private var reads = 0
        var mediaReads: Int { lock.withLock { reads } }
        var peakRequest: Int { lock.withLock { largestRequest } }

        init() throws {
            let lead = 4 * 1024 * 1024
            let trail = 1024 * 1024
            var raw = Array(try Data(contentsOf: mediaFixtureURL("rgbw.mp4")))
            var mdat: Int?
            var shifted = 0
            func read32(_ start: Int) -> Int {
                raw[start..<(start + 4)].reduce(0) { ($0 << 8) | Int($1) }
            }
            func be32(_ value: Int) -> [UInt8] {
                withUnsafeBytes(of: UInt32(value).bigEndian) { Array($0) }
            }
            func visit(_ range: Range<Int>) throws {
                var off = range.lowerBound
                while off + 8 <= range.upperBound {
                    let size = read32(off)
                    guard size >= 8, size <= range.upperBound - off else { throw CocoaError(.fileReadCorruptFile) }
                    let kind = String(decoding: raw[(off + 4)..<(off + 8)], as: UTF8.self)
                    switch kind {
                    case "stco":
                        guard size >= 16, read32(off + 12) <= (size - 16) / 4 else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        for i in 0..<read32(off + 12) {
                            let start = off + 16 + i * 4
                            let offset = read32(start) + lead
                            raw.replaceSubrange(start..<(start + 4), with: be32(offset))
                            shifted += 1
                        }
                    case "moov", "trak", "mdia", "minf", "stbl":
                        try visit((off + 8)..<(off + size))
                    case "mdat":
                        mdat = off
                    default:
                        break
                    }
                    off += size
                }
            }
            try visit(raw.indices)
            guard let mdat, shifted > 0 else { throw CocoaError(.fileReadCorruptFile) }
            media = (mdat + lead)..<(raw.count + lead)
            length = UInt64(raw.count + lead + trail)
            segments = [
                (0, Array(raw[..<mdat])),
                (mdat, be32(lead) + Array("free".utf8)),
                (media.lowerBound, Array(raw[mdat...])),
                (media.upperBound, be32(trail) + Array("free".utf8)),
            ]
        }

        func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Int {
            guard offset < length, !destination.isEmpty else { return 0 }
            let count = min(destination.count, Int(length - offset))
            let start = Int(offset)
            let range = start..<(start + count)
            lock.withLock {
                largestRequest = max(largestRequest, destination.count)
                if media.overlaps(range) { reads += 1 }
            }
            destination.prefix(count).initializeMemory(as: UInt8.self, repeating: 0)
            for segment in segments {
                let overlap = range.clamped(to: segment.start..<(segment.start + segment.bytes.count))
                guard !overlap.isEmpty else { continue }
                segment.bytes.withUnsafeBytes { bytes in
                    let source = (overlap.lowerBound - segment.start)..<(overlap.upperBound - segment.start)
                    let target = (overlap.lowerBound - start)..<(overlap.upperBound - start)
                    let out = UnsafeMutableRawBufferPointer(rebasing: destination[target])
                    out.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[source]))
                }
            }
            return count
        }
    }

    @Test func pausedPostersSeekThroughSparseMediaRanges() throws {
        let bytes = try PaddedMP4()
        let player = Player.stream(MediaStream(bytes))
        #expect(player.state == .ready)
        let first = try #require(player.surface.currentFrame())
        #expect(first.displaySize.0 == 64)
        #expect(first.displaySize.1 == 36)
        let firstTime = try #require(player.presentedTime)
        #expect(abs(firstTime) < 0.05)
        player.seek(to: 0.5)
        let second = try #require(player.surface.currentFrame())
        #expect(first.id != second.id)
        let secondTime = try #require(player.presentedTime)
        #expect(abs(secondTime - 0.5) < 0.05)
        if case .bytes(let a) = first.source, case .bytes(let b) = second.source {
            #expect(a.planes != b.planes)
        }
        #expect(bytes.mediaReads > 0)
        #if os(Linux)
        #expect(bytes.peakRequest <= 256 * 1024)
        #elseif canImport(AVFoundation)
        #expect(bytes.peakRequest <= 128 * 1024)
        #endif
    }

    @Test func probeWithoutPlayback() throws {
        let bytes = try Data(contentsOf: mediaFixtureURL("rgbw.mp4"))
        let stream = MediaStream.fromBytes(bytes, mime: "video/mp4", ext: "mp4")
        let info = try probeMedia(.stream(stream))
        #expect(info.naturalSize != nil)
        #expect((info.duration ?? 0) > 0)
        #expect((info.frameDuration ?? 0) > 0)
        #expect(info == (try MediaInfo.probe(.file(mediaFixtureURL("rgbw.mp4")))))
        let audio = try MediaInfo.probe(mediaFixtureURL("silence.wav").path)
        #expect(audio.hasSound)
        #expect(audio.frameDuration == nil)
        #expect(audio.naturalSize == nil)
    }

    @Test func pausedPostersSurviveMetadataAndSeek() throws {
        let bytes = try Data(contentsOf: mediaFixtureURL("rgbw.mp4"))
        let player = Player.stream(.fromBytes(bytes, mime: "video/mp4", ext: "mp4"))
        #expect(player.state == .ready)
        let first = try #require(player.surface.currentFrame()?.id)
        player.seek(to: 0.5)
        let second = try #require(player.surface.currentFrame()?.id)
        #expect(first != second)
        #expect((player.presentedTime ?? 0) > 0)
    }
    #endif

    #if canImport(AVFoundation) && !os(watchOS)
    @Test func retainedLoaderOutlivesMetadataProbe() async throws {
        let provider = try PaddedMP4()
        func open() async throws -> AVAssetImageGenerator {
            let stream = MediaStream(provider)
            let asset = MediaSource.stream(stream).makeAVAsset(url: stream.url, headers: [])
            _ = try await asset.load(.duration)
            return AVAssetImageGenerator(asset: asset)
        }
        let generator = try await open()
        let asset = try #require(generator.asset as? AVURLAsset)
        #expect(asset.resourceLoader.delegate is MediaStreamLoader)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let first = try await generator.image(at: .zero)
        let second = try await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600))
        #expect(abs(first.actualTime.seconds) < 0.05)
        #expect(abs(second.actualTime.seconds - 0.5) < 0.05)
        #expect(provider.mediaReads > 0)
        #expect(provider.peakRequest <= 128 * 1024)
        #expect(asset.resourceLoader.delegate is MediaStreamLoader)
    }
    #endif
}
