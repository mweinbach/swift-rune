#if os(Linux) && canImport(CRuneMedia)
import Foundation
import Testing
@testable import Rune

@Suite("Linux GStreamer sources and transport")
struct LinuxMediaTests {
    @Test func sourceValidationAndURIEncoding() throws {
        for uri in ["https://example.com/clip.mp4", "http://127.0.0.1:8080/live.webm", "file:///tmp/a.mp4",
                    "rtsp://example.com/input", "rtsps://example.com/input", "udp://localhost:9300"] {
            #expect(try LinuxMediaSource.validateURL(uri) == uri)
        }
        #expect(try LinuxMediaSource.validateURL("file://localhost/tmp/a.mp4") == "file:///tmp/a.mp4")
        for value in ["", "clip.mp4", "javascript:alert(1)", "file://other/share/a.mp4", "https://host/a\r\nb",
                      "https://host/a%00", "https://", "lib://untrusted"] {
            #expect(throws: NativeSurfaceError.self) { try LinuxMediaSource.validateURL(value) }
        }
        #expect(LinuxMediaSource.percentEncodeFilePath("/tmp/my clip #1%20.mp4") == "file:///tmp/my%20clip%20%231%2520.mp4")
        #expect(LinuxMediaSource.percentEncodeFilePath("🌵.mp4") == "file:///%F0%9F%8C%B5.mp4")
        try LinuxMediaSource.validate(.init(source: .parse("clip.mp4")))
        #expect(throws: NativeSurfaceError.self) { try LinuxMediaSource.validate(.init(source: .parse("   "))) }
        let empty = MediaStream.fromBytes([], mime: "video/mp4", ext: "mp4")
        #expect(throws: NativeSurfaceError.self) { try LinuxMediaSource.validate(.init(source: .stream(empty))) }
        #expect(throws: NativeSurfaceError.self) {
            try DesktopMediaSource(request: .init(source: .file(FileManager.default.temporaryDirectory)))
        }
    }

    @Test func headersStayPrivateAndUnsafeSyntaxNeverReachesANetworkWorker() throws {
        try DesktopMediaSource.validateHeaders([("Authorization", "Bearer private-token")])
        for header in [("Bad:Name", "private-token"), ("", "private-token"),
                       ("Authorization", "Bearer private-token\r\nX-Injected: 1"), ("X-Other", "private-token\0")] {
            do {
                let request = MediaRequest(source: .parse("https://example.com/clip.mp4"), headers: [header])
                _ = try DesktopMediaSource(request: request)
                Issue.record("Unsafe header accepted")
            } catch {
                let message = String(describing: error)
                #expect(message.contains("header"))
                #expect(!message.contains("private-token"))
            }
        }
    }

    private final class RecordingProvider: ByteStream, @unchecked Sendable {
        private let lock = NSLock()
        private let data: Data
        private let shortRead: Int
        let length: UInt64
        let mime: String
        let ext: String
        private var total: UInt64 = 0
        private var largest = 0
        private var seeks = 0

        init(_ bytes: Data, length: UInt64? = nil, mime: String, ext: String, shortRead: Int) {
            data = bytes
            self.length = length ?? UInt64(bytes.count)
            self.mime = mime
            self.ext = ext
            self.shortRead = shortRead
        }

        func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) throws -> Int {
            let count = min(Int(clamping: length - offset), min(shortRead, destination.count))
            lock.withLock {
                total += UInt64(count)
                largest = max(largest, destination.count)
                if offset != total - UInt64(count) { seeks += 1 }
            }
            for i in 0..<count {
                let index = Int(offset) + i
                destination[i] = index < data.count ? data[index] : 0
            }
            return count
        }

        var snapshot: (read: UInt64, largest: Int, seeks: Int) {
            lock.withLock { (total, largest, seeks) }
        }
    }

    @Test func sparseStreamsAreReadOnDemandAndKeepIndependentCursors() throws {
        let bytes: UInt32 = 16 * 1024 * 1024
        let provider = RecordingProvider(FakeMicrophone.wavHeader(rate: 48_000, dataBytes: bytes),
                                         length: UInt64(bytes) + 44, mime: "audio/wav", ext: "wav", shortRead: 1024)
        let stream = MediaStream(provider)
        let source = try DesktopMediaSource(request: .init(source: .stream(stream)))
        #expect(provider.snapshot.read == 0)
        #expect(source.url.scheme == "rune-stream")
        let first = try DesktopMediaDecoder(source: source, kind: .audio, headless: true)
        let second = try DesktopMediaDecoder(source: source, kind: .audio, headless: true)
        #expect(first.meta.hasSound && first.meta.duration == second.meta.duration)
        #expect(abs((first.meta.duration ?? 0) - Double(bytes) / 96_000) < 0.001)
        try first.setTransport(.init(source: .stream(stream), kind: .audio), seek: 10)
        try second.setTransport(.init(source: .stream(stream), kind: .audio), seek: 20)
        let snapshot = provider.snapshot
        #expect(snapshot.read > 0 && snapshot.read < UInt64(bytes))
        #expect(snapshot.largest <= 256 * 1024)
        #expect(snapshot.seeks > 0)
    }

    @Test func sequentialStillReadsRetainTheVariableRateSamplesOriginalPTS() throws {
        let request = MediaRequest(source: .file(mediaFixtureURL("rgbw-variable-rate.mp4")), muted: true)
        let source = try DesktopMediaSource(request: request)
        let decoder = try DesktopMediaDecoder(source: source, kind: .video, headless: true)
        for (target, expected) in [(0.0, 0.0), (0.04, 0.0), (0.1, 0.06), (0.35, 0.06),
                                   (0.48, 0.4), (0.6, 0.59), (0.8, 0.59)] {
            guard case .bytes(let picture)? = try decoder.frame(at: target) else {
                Issue.record("No picture in sequential GStreamer scan")
                return
            }
            #expect(picture.format == .nv12Video)
            #expect(abs(try #require(decoder.lastPictureTime) - expected) < 0.001)
        }
        let back = try decoder.frame(at: 0)
        #expect(back != nil)
        #expect(decoder.lastPictureTime == 0)
        #expect(decoder.negotiatedMetadata == decoder.meta)
    }

    @Test func shortReadsDecodeARealPosterAndReaderErrorsFailCleanly() throws {
        let bytes = try Data(contentsOf: mediaFixtureURL("rgbw.mp4"))
        let provider = RecordingProvider(bytes, mime: "video/mp4", ext: "mp4", shortRead: 11)
        let stream = MediaStream(provider)
        let player = Player.stream(stream)
        #expect(player.state == .ready)
        let first = try #require(player.surface.currentFrame()?.id)
        player.seek(to: 0.5)
        #expect(player.surface.currentFrame()?.id != first)
        #expect(provider.snapshot.read > 0)
        let broken = RecordingProvider(Data(), length: 100, mime: "video/mp4", ext: "mp4", shortRead: 0)
        #expect(throws: NativeSurfaceError.self) { try probeMedia(MediaStream(broken)) }
    }
}
#endif
