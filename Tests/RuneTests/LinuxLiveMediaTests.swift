#if os(Linux) && canImport(CRuneMedia)
import Foundation
import Testing
@testable import Rune

@Suite("GStreamer live worker")
struct LinuxLiveMediaTests {
    // The enabled gate is process-wide. Keep the native worker test separate
    // from deterministic, headless clock tests in the same test run.
    @Test func livePlaybackSeeksTransportAndLooping() async {
        await #expect(processExitsWith: .success) { try await Self.exerciseTransport() }
    }

    private static func waitUntil(_ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(done())
    }

    private static func exerciseTransport() async throws {
        MediaPlaybackGate.enable()
        let video = Player(MediaRequest(source: .file(mediaFixtureURL("rgbw.mp4")), muted: true))
        try await waitUntil { video.state == .ready && video.presentedTime != nil }
        let poster = try #require(video.surface.currentFrame()?.id)
        video.seekFast(to: 0.86)
        video.seek(to: 0.38)
        try await waitUntil { !video.isSeeking && video.surface.currentFrame()?.id != poster }
        try #require(abs(video.time - 0.38) < 0.01)
        try #require((video.presentedTime ?? -1) >= 0.25 && (video.presentedTime ?? 1) < 0.5)
        video.step(by: 1)
        try await waitUntil { !video.isSeeking }
        try #require((video.presentedTime ?? -1) >= 0.5)
        video.setRate(1.5)
        video.setVolume(0.6)
        video.play()
        try await waitUntil { video.state == .ended }
        video.play()
        try await waitUntil { !video.isSeeking && (video.presentedTime ?? 1) < 0.5 }
        video.pause()
        try #require(!video.isPlaying)

        let audio = Player(MediaRequest(source: .file(mediaFixtureURL("silence.wav")), kind: .audio, muted: true))
        try await waitUntil { audio.state == .ready }
        audio.seek(to: 0.23)
        try await waitUntil { !audio.isSeeking }
        try #require(abs(audio.time - 0.23) < 0.01)
        audio.setLooping(true)
        audio.play()
        try await waitUntil { audio.time > 0.33 }
        try await waitUntil { audio.time < 0.2 }
        try #require(audio.isPlaying && audio.presentedTime == nil)
        audio.setLooping(false)
        try await waitUntil { audio.state == .ended }
    }
}
#endif
