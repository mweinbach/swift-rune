import Foundation
import Testing
@testable import Rune

@Suite("Media source and metadata probing")
struct MediaInfoTests {
    private struct Pattern: ByteStream {
        let length: UInt64
        let failAt: UInt64
        let mime = "application/x-pattern"
        let ext = "BIN"

        func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) throws -> Int {
            guard offset < failAt else { throw CocoaError(.fileReadNoPermission) }
            let count = min(destination.count, 3)
            for i in 0..<count { destination[i] = UInt8(truncatingIfNeeded: offset + UInt64(i)) }
            return count
        }
    }

    @Test func customStreamsPreserveHintsAndForwardReadErrors() throws {
        let short = MediaStream(Pattern(length: 8, failAt: 8))
        #expect(short.ext == "BIN")
        #expect(Player.extensionFromLastSegment(of: .stream(short)) == "bin")
        #expect(short.mime == "application/x-pattern")
        #expect(try short.readToEnd() == Data(0..<8))
        #expect(throws: CocoaError(.fileReadNoPermission)) {
            try MediaStream(Pattern(length: 8, failAt: 3)).readToEnd()
        }
        #expect(throws: CocoaError(.fileReadTooLarge)) {
            try MediaStream(Pattern(length: .max, failAt: 0)).readToEnd()
        }
        #expect(MediaStream.fromBytes([], mime: "audio/wav", ext: " ..WAV\n").ext == "wav")
        guard case .url = MediaSource.parse("rtsp://host/stream") else {
            Issue.record("An explicit non-file URL was parsed as a disk path")
            return
        }
    }

    @Test func emptyMediaInfoAndMetadataNormalization() {
        let empty = MediaInfo()
        #expect(empty.duration == nil)
        #expect(empty.frameDuration == nil)
        #expect(empty.naturalSize == nil)
        #expect(!empty.hasSound)
        #expect(empty.gamut == .srgb)
        let video = VideoMeta(duration: 12.5, size: (1920, 1080), hasSound: true, reportedFrameDuration: 1 / 60)
        let info = MediaInfo(meta: video, gamut: .displayP3)
        #expect(info.duration == 12.5)
        #expect(info.naturalSize?.0 == 1920)
        #expect(info.naturalSize?.1 == 1080)
        #expect(info.frameDuration == 1.0 / 60.0)
        #expect(info.hasSound)
        #expect(info.gamut == .displayP3)
        for bad in [0, -0.0, -1.5, .nan, .infinity, -.infinity] as [Double] {
            var changed = video
            changed.duration = bad
            changed.reportedFrameDuration = bad
            let invalid = MediaInfo(meta: changed)
            #expect(invalid.duration == nil)
            #expect(invalid.frameDuration == nil)
        }
        for size: (UInt32, UInt32) in [(0, 0), (0, 720), (1280, 0)] {
            #expect(MediaInfo(meta: VideoMeta(size: size)).naturalSize == nil)
        }
    }

    @Test func wideVideoPrimariesUseACompatibleDisplayGamut() {
        for wide: Int32 in [9, 11, 12] { #expect(MediaInfo.gamutFromCICPPrimaries(wide) == .displayP3) }
        for standard: Int32 in [-1, 0, 1, 2, 4, 5, 6, 7, 8, 10, 22, 999] {
            #expect(MediaInfo.gamutFromCICPPrimaries(standard) == .srgb)
        }
    }

    @Test func missingSourcesDirectoriesAndRemoteFileHostsFailCleanly() {
        let dir = FileManager.default.temporaryDirectory
        let missing = dir.appendingPathComponent("missing-rune-\(UUID().uuidString).mp4")
        #expect(throws: (any Error).self) { try MediaInfo.probe(missing) }
        #expect(throws: (any Error).self) { try probeMedia(missing.path) }
        #expect(throws: (any Error).self) { try probeMedia(.file(missing)) }
        #expect(throws: (any Error).self) { try MediaInfo.probe(dir) }
        #expect(throws: (any Error).self) { try MediaInfo.probe("file://other.example/clip.mp4") }
        do {
            _ = try Player.request(missing.absoluteString).header("Authorization", "Bearer hidden-secret").probe()
            Issue.record("Missing asset probe succeeded")
        } catch { #expect(!String(describing: error).contains("hidden-secret")) }
    }

    #if (canImport(AVFoundation) && !os(watchOS)) || (canImport(CRuneMedia) && (os(Linux) || os(Windows)))
    @Test func independentOffThreadProbesAgree() async throws {
        let wav = mediaFixtureURL("silence.wav")
        let expected = try MediaInfo.probe(wav)
        #expect(expected.hasSound)
        #expect(expected.duration.map { $0 > 0 } == true)
        #expect(expected.naturalSize == nil)
        try await withThrowingTaskGroup(of: MediaInfo.self) { group in
            for index in 0..<4 {
                group.addTask { index.isMultiple(of: 2) ? try probeMedia(wav) : try MediaInfo.probe(wav.path) }
            }
            for try await result in group { #expect(result == expected) }
        }
    }
    #endif

    #if os(Linux) && canImport(CRuneMedia)
    @Test func nativeMediaProvidersChooseOggAndWebMCodecs() throws {
        for name in ["sine-vorbis.ogg", "sine-opus.ogg", "sine-opus.webm"] {
            let file = mediaFixtureURL(name)
            let player = Player.audio(.file(file))
            #expect(player.state == .ready)
            #expect(player.hasSound == true)
            let metadata = try probeMedia(file)
            #expect(metadata.hasSound)
            #expect(metadata.naturalSize == nil)
        }
    }
    #endif
}
