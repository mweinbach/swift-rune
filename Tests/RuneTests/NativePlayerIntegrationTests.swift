#if os(macOS) || (canImport(CRuneMedia) && (os(Linux) || os(Windows)))
import Foundation
import Testing
@testable import Rune

/// Exercise the same native Player path as a window on the main run loop.
/// Run with RUNE_LIVE_PLAYER_TESTS=1 swift test --filter NativePlayerIntegrationTests.
/// Each subprocess owns its playback gate, surface callbacks, and parked player pool.
@Suite("Native player transport", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["RUNE_LIVE_PLAYER_TESTS"] == "1"))
struct NativePlayerIntegrationTests {
    @Test func streamedPCMPlaysThroughEnd() async {
        await #expect(processExitsWith: .success) { try await Self.streamedPCM() }
    }

    @Test func exactSeekThenStep() async {
        await #expect(processExitsWith: .success) { try await Self.seekAndStep() }
    }

    @Test func multiplePlayersAndReusedSurfaces() async {
        await #expect(processExitsWith: .success) { try await Self.handoffs() }
    }

    @Test func seekingBeforeAndDuringPlayback() async {
        await #expect(processExitsWith: .success) { try await Self.seekWhilePlaying() }
    }

    @MainActor
    private static func pull(_ clip: Player) {
        _ = clip.pull(clock: ProcessInfo.processInfo.systemUptime, wake: nil)
    }

    @MainActor
    private static func wait(_ clip: Player, _ what: String, limit: Duration = .seconds(5),
                             until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + limit
        repeat {
            pull(clip)
            if done() { return }
            if clip.state.isFailed { break }
            try await Task.sleep(for: .milliseconds(5))
        } while ContinuousClock.now < deadline
        let diagnostic = "\(what) state \(clip.state), time \(clip.time), " +
            "presented \(String(describing: clip.presentedTime)), seeking \(clip.isSeeking)"
        try #require(done(), Comment(rawValue: diagnostic))
    }

    @MainActor
    private static func dwell(_ clip: Player, count: Int, delay: Int = 15) async throws {
        for _ in 0..<count {
            pull(clip)
            try await Task.sleep(for: .milliseconds(delay))
        }
    }

    @MainActor
    private static func streamedPCM() async throws {
        #if os(macOS)
        func decodedFiles() -> Set<String> {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rune-audio")
            return Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        }
        let before = decodedFiles()
        #endif
        // A 200 ms, mono, signed 16-bit PCM WAV, entirely in memory.
        var bytes = FakeMicrophone.wavHeader(rate: 48_000, dataBytes: 19_200)
        for sample in 0..<9_600 {
            let value = Int16(sin(2 * .pi * 440.0 * Double(sample) / 48_000) * 0.25 * 32_767)
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        let stream = MediaStream.fromBytes(bytes, mime: "audio/wav", ext: "wav")
        try #require(stream.mime == "audio/wav" && stream.ext == "wav" && stream.length == 19_244)
        let info = try probeMedia(.stream(stream))
        try #require(info.hasSound && info.naturalSize == nil)
        try #require(abs((info.duration ?? 0) - 0.2) < 0.01)
        MediaPlaybackGate.enable()
        let clip = Player.audioStream(stream, muted: true)
        clip.play()
        try await wait(clip, "loading stream") { clip.state != .loading }
        try #require(clip.state == .playing)
        let duration = try #require(clip.duration)
        try #require(abs(duration - 0.2) < 0.01)
        try await wait(clip, "advancing stream") { clip.time > 0.05 }
        try await wait(clip, "finishing stream") { clip.state == .ended }
        try #require(abs(clip.time - duration) < 0.05)
        try #require(clip.presentedTime == nil)
        #if os(macOS)
        try withExtendedLifetime(clip) {
            try #require(decodedFiles() == before)
        }
        #endif
    }

    private final class Pushes: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func pushed() { lock.withLock { count += 1 } }
    }

    @MainActor
    private static func seekAndStep() async throws {
        MediaPlaybackGate.enable()
        let clip = Player.file(mediaFixtureURL("rgbw.mp4").path)
        let pushes = Pushes()
        clip.surface.setWaker { pushes.pushed() }
        try await warm(clip)
        try #require(abs((clip.frameDuration ?? 0) - 0.25) < 0.001)
        let tick = 1.0 / 16_384
        for target in [0, 0.06, 0.125, 0.18, 0.25 - tick, 0.25, 0.31, 0.43, 0.5 - tick,
                       0.56, 0.68, 0.75, 0.81, 0.93, 1 - tick] {
            #if os(Windows)
            // Media Foundation chooses the nearest sample, breaking ties downward.
            let from = min(0.75, ceil(target * 4 - 0.5) / 4)
            #else
            let from = floor(target * 4) / 4
            #endif
            for delta: Int32 in [-1, 1] {
                try await seek(clip, target, expecting: from)
                #if os(Linux)
                // qtdemux can round the last MP4 tick to the next sample.
                // Step relative to the picture that actually landed.
                let actual = try #require(clip.presentedTime)
                let base = floor(actual * 4) / 4
                #else
                let base = from
                #endif
                let want = base + Double(delta) / 4
                if want < 0 || want > 0.75 {
                    let before = pushes.value
                    clip.step(by: delta)
                    pull(clip)
                    try #require(!clip.isSeeking && pushes.value == before)
                } else {
                    try await step(clip, pushes, delta, expecting: want)
                }
            }
        }
        try await seek(clip, 0, expecting: 0)
        for (delta, want) in [(1, 0.25), (1, 0.5), (1, 0.75), (-1, 0.5), (-1, 0.25), (-1, 0)] {
            try await step(clip, pushes, Int32(delta), expecting: want)
        }
        clip.step(by: 1)
        pull(clip)
        clip.seek(to: 0.75)
        try await wait(clip, "overriding step") { !clip.isSeeking && shows(clip, 0.75) }

        #if os(macOS)
        // AVPlayerItem.step walks actual samples, even when several nominal
        // frame periods lie between two successive presentation timestamps.
        let vfr = Player.file(mediaFixtureURL("rgbw-variable-rate.mp4").path)
        let vfrPushes = Pushes()
        vfr.surface.setWaker { vfrPushes.pushed() }
        try await warm(vfr)
        for (target, from, delta, want) in [(0.3, 0.06, 1, 0.4), (0.3, 0.06, -1, 0),
                                             (0.77, 0.59, -1, 0.4), (0.05, 0, 1, 0.06)] {
            try await seek(vfr, target, expecting: from)
            try await step(vfr, vfrPushes, Int32(delta), expecting: want)
        }
        #endif
    }

    @MainActor
    private static func warm(_ clip: Player) async throws {
        #if os(macOS)
        clip.play()
        try await wait(clip, "opening AVPlayer") { clip.state == .playing && clip.presentedTime != nil }
        clip.pause()
        try await dwell(clip, count: 1, delay: 50)
        #endif
        try await wait(clip, "opening paused player", limit: .seconds(15)) {
            clip.state == .ready && clip.presentedTime != nil && !clip.isSeeking
        }
    }

    private static func shows(_ clip: Player, _ pts: Double) -> Bool {
        guard let shown = clip.presentedTime else { return false }
        #if os(Linux)
        // GStreamer clips the first sample of a segment to the exact seek target.
        return shown >= pts - 1e-9 && shown < pts + 0.25
        #else
        return abs(shown - pts) < 0.001
        #endif
    }

    @MainActor
    private static func seek(_ clip: Player, _ target: Double, expecting from: Double) async throws {
        if shows(clip, from) {
            clip.seek(to: from < 0.5 ? 0.75 : 0)
            try await wait(clip, "moving away from \(from)") { !clip.isSeeking && !shows(clip, from) }
        }
        clip.seek(to: target)
        try await wait(clip, "seeking to \(target) for \(from)") {
            guard !clip.isSeeking else { return false }
            #if os(Linux)
            if let shown = clip.presentedTime, shown < 1, abs(shown - target) <= 1.0 / 16_384 { return true }
            #endif
            return shows(clip, from)
        }
        #if os(macOS)
        try await dwell(clip, count: 8, delay: 10)
        #endif
    }

    @MainActor
    private static func step(_ clip: Player, _ pushes: Pushes, _ delta: Int32, expecting pts: Double) async throws {
        let before = pushes.value
        clip.step(by: delta)
        try await wait(clip, "stepping by \(delta) to \(pts)") { !clip.isSeeking && shows(clip, pts) }
        #if os(macOS)
        try await dwell(clip, count: 8, delay: 10)
        #endif
        try #require(shows(clip, pts))
        try #require(pushes.value == before + 1)
    }

    @MainActor
    private static func handoffs() async throws {
        MediaPlaybackGate.enable()
        let path = mediaFixtureURL("rgbw.mp4").path
        let first = Player.file(path, looping: true)
        first.play()
        try await wait(first, "first frame after startup") {
            first.state == .playing && (first.presentedTime ?? 0) >= 0.25
        }
        first.pause()
        pull(first)
        let held = try #require(first.surface.currentFrame()?.id)
        let position = first.time
        let presented = first.presentedTime
        try #require(first.state == .ready)

        let second = Player.file(path)
        second.play()
        try await wait(second, "advancing second player") {
            second.state == .playing && (second.presentedTime ?? 0) > 0 && second.time > 0.2
        }
        try await wait(second, "second player end") { second.state == .ended }
        try #require(first.state == .ready)
        try #require(abs(first.time - position) < 1e-6)
        try #require(first.presentedTime == presented)
        try #require(first.surface.currentFrame()?.id == held)

        // Keep more paused players alive than fit in the native parking pool.
        // Pausing without another pull simulates moving off screen.
        var parked = [Player]()
        for round in 0..<6 {
            let next = Player.file(path, looping: true)
            if round % 2 == 1 {
                next.preload()
                try await wait(next, "preloading \(round)") { next.state == .ready && next.presentedTime != nil }
            }
            let revision = next.surface.revision
            next.play()
            try await wait(next, "handoff \(round)") {
                next.state == .playing && next.time > 0.25 && (next.presentedTime ?? 0) > 0
                    && next.surface.revision > revision
            }
            next.pause()
            parked.append(next)
        }
        let revision = first.surface.revision
        first.play()
        try await wait(first, "resuming first") { first.state == .playing && first.surface.revision > revision }
        first.pause()
        let a = Player.file(path, looping: true)
        let b = Player.file(path, looping: true)
        a.play()
        b.play()
        try await wait(a, "simultaneous playback") {
            pull(b)
            return (a.presentedTime ?? 0) >= 0.25 && (b.presentedTime ?? 0) >= 0.25
        }
        a.pause()
        b.pause()
        withExtendedLifetime(parked) {}
        parked.removeAll()

        let feed = [path, mediaFixtureURL("quadrants-rot90.mp4").path, path].map { Player.file($0, looping: true) }
        for index in [0, 1, 2, 2, 1, 0, 0, 1, 2, 1, 0] {
            let clip = feed[index]
            try await dwell(clip, count: 4)
            let time = clip.time
            let revision = clip.surface.revision
            clip.play()
            try await wait(clip, "resuming clip \(index)", limit: .milliseconds(1_500)) {
                clip.state == .playing && abs(clip.time - time) > 0.08 && clip.surface.revision > revision
            }
            try await dwell(clip, count: 3)
            clip.pause()
        }
    }

    @MainActor
    private static func seekWhilePlaying() async throws {
        MediaPlaybackGate.enable()
        let path = mediaFixtureURL("rgbw.mp4").path
        for _ in 0..<4 {
            let clip = Player.file(path)
            clip.seek(to: 0.5)
            try await dwell(clip, count: 4)
            try #require(abs(clip.time - 0.5) < 0.001)
            clip.play()
            try await wait(clip, "starting at requested frame") {
                clip.state == .playing && !clip.isSeeking && (clip.presentedTime ?? 0) >= 0.48 && clip.time >= 0.48
            }
            try await wait(clip, "advancing from seek") { clip.time > 0.6 || clip.state == .ended }
            clip.pause()
        }

        for _ in 0..<5 {
            let clip = Player.file(path)
            clip.play()
            try await wait(clip, "starting before seek") { clip.state == .playing && clip.presentedTime != nil }
            clip.seek(to: 0.55)
            var high = 0.0
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                try await Task.sleep(for: .milliseconds(10))
                pull(clip)
                try #require(clip.time >= 0.53)
                if !clip.isSeeking, let pts = clip.presentedTime, pts >= 0.45 {
                    try #require(pts + 0.001 >= high)
                    high = max(high, pts)
                }
                if clip.state == .ended || clip.time >= 0.85 { break }
            } while ContinuousClock.now < deadline
            try #require(clip.state == .ended || clip.time >= 0.85)
            clip.pause()
        }
    }
}
#endif
