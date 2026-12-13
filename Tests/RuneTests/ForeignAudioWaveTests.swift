#if OggAudio && canImport(CRuneForeignAudio)
import Foundation
import Testing
@testable import Rune

@Suite("Optional Ogg and Matroska audio decoding")
struct ForeignAudioWaveTests {
    @Test func opusesAndVorbisBecomePlayablePCMWaves() throws {
        for (name, rate, channels): (String, UInt32, UInt16) in [
            ("sine-vorbis.ogg", 22_050, 2),
            ("sine-opus.ogg", 48_000, 1),
            ("sine-opus.webm", 48_000, 1)
        ] {
            let source = mediaFixtureURL(name)
            let bytes = try Data(contentsOf: source)
            #expect(ForeignAudioWave.sniff(bytes))
            var wave: ForeignAudioWave? = try ForeignAudioWave.decode(bytes)
            let url = try #require(wave?.url)
            let clip = try AudioClip.fromFile(url)
            #expect(clip.sampleRate == rate)
            #expect(clip.channels == channels)
            #expect(abs(clip.duration - 0.5) < 0.03)
            if name == "sine-opus.ogg" { #expect(clip.totalFrames == 24_000) }
            let n = clip.samples.count
            let middle = clip.samples[(n / 4)..<(3 * n / 4)]
            let rms = sqrt(middle.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(middle.count))
            #expect((0.05..<0.6).contains(rms))
            wave = nil
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #if os(macOS)
            let player = Player.audio(.file(source))
            #expect(player.state == .ready)
            #expect(abs((player.duration ?? 0) - 0.5) < 0.03)
            #endif
        }
    }

    @Test func customStreamDetectionAndMalformedInputs() throws {
        let opus = try Data(contentsOf: mediaFixtureURL("sine-opus.ogg"))
        let unlabeled = MediaStream.fromBytes(opus, mime: "application/octet-stream", ext: "")
        let request = MediaRequest(source: .stream(unlabeled), kind: .audio)
        #expect(!ForeignAudioWave.recognizes(request.source))
        let wave = try #require(try ForeignAudioWave.open(request, sniffFirst: true))
        #expect(try AudioClip.fromFile(wave.url).totalFrames == 24_000)
        #if os(macOS)
        #expect(request.audio().state == .ready)
        #endif
        #expect(!ForeignAudioWave.sniff(Data("RIFF\0\0\0\0WAVE".utf8)))
        for data in [Data(), Data("OggS but not really".utf8), Data([0x1a, 0x45, 0xdf, 0xa3])] {
            #expect(throws: NativeSurfaceError.self) { try ForeignAudioWave.decode(data) }
        }
    }

    @Test func wavLimitsAreCheckedBeforeArithmetic() throws {
        let limit = ForeignAudioWave.maxSamples
        let header = try ForeignAudioWave.header(rate: 48_000, channels: 2, samples: limit)
        #expect(header.count == 44)
        #expect(header.starts(with: "RIFF".utf8))
        #expect(header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian } == UInt32.max - 1)
        for count in [limit + 1, .max] {
            #expect(throws: NativeSurfaceError.self) {
                try ForeignAudioWave.header(rate: 48_000, channels: 2, samples: count)
            }
        }
        #expect(throws: NativeSurfaceError.self) { try ForeignAudioWave.header(rate: .max, channels: 2, samples: 1) }
        #expect(throws: NativeSurfaceError.self) { try ForeignAudioWave.header(rate: 1, channels: .max, samples: 1) }
    }

    @Test func sweepingNeverFollowsLinksOrRemovesDirectories() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: dir) }
        let directory = dir.appendingPathComponent("directory.wav")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        let aged = dir.appendingPathComponent("old.wav"), fresh = dir.appendingPathComponent("fresh.wav")
        let link = dir.appendingPathComponent("link.wav")
        try Data([1]).write(to: aged)
        try Data([1]).write(to: fresh)
        try files.createSymbolicLink(at: link, withDestinationURL: fresh)
        let now = Date(timeIntervalSinceNow: 90_000)
        try files.setAttributes([.modificationDate: now], ofItemAtPath: fresh.path)
        ForeignAudioWave.sweep(dir, now: now)
        #expect(!files.fileExists(atPath: aged.path))
        #expect(files.fileExists(atPath: fresh.path))
        #expect(files.fileExists(atPath: directory.path))
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == fresh.path)
    }
}
#endif
