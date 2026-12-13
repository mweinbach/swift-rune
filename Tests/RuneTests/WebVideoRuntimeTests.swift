import Foundation
import Testing
@testable import Rune

@Suite("Browser playback, WebVTT tracks and picture-in-picture")
struct WebVideoRuntimeTests {
    private func mounted() -> WebVideoRuntime {
        let runtime = WebVideoRuntime()
        runtime.enable([.enabled, .videoFrameCallback, .documentPiP, .requestPiP])
        return runtime
    }

    private func video(_ runtime: WebVideoRuntime) -> WebVideoPlayback {
        WebVideoPlayback(request: MediaRequest(source: .parse("https://video.test/clip.webm")), runtime: runtime)
    }

    private func event(_ report: WebVideoReport) -> WebVideoPageEvent {
        WebVideoPageEvent(id: report.id, kind: "state", fields: report.fields.map { $0.isFinite ? $0 : nil },
                          infiniteDuration: report.duration == .infinity, message: report.error?.message)
    }

    @Test func lazyCreationAndNoCrossReactorReuse() throws {
        let first = WebVideoRuntime(), second = mounted()
        var player: WebVideoPlayback? = video(first)
        let other = video(second)
        #expect(player?.id == other.id)
        #expect(player?.createElement() == nil)
        #expect(!first.enabled)
        first.enable([.enabled])
        #expect(first.commands().isEmpty)
        #expect(player?.createElement() == 1)
        #expect(player?.createElement() == 1)
        let commands = try #require(first.commands().first?.commands)
        #expect(commands == [.create(id: 1, seq: 1, kind: .video, url: "https://video.test/clip.webm",
                                     muted: true, volume: 1), .setMuted(id: 1, seq: 2, muted: true)])
        #expect(first.commands().isEmpty)
        player = nil
        #expect(first.commands().first?.dispose == true)
        #expect(first.commands().isEmpty)
        #expect(second.commands().isEmpty)
        #expect(other.createElement() == 1)
        #expect(second.commands().first?.commands.first?.op == "create")
        second.reset()
        #expect(second.player(1) == nil)
    }

    @Test func streamUsesBoundedBlobPartsAndURLHeadersFailBeforeCreation() throws {
        let runtime = mounted()
        let stream = MediaStream.fromBytes(Data(repeating: 2, count: 360_000), mime: "audio/mp4", ext: "m4a")
        let audio = WebVideoPlayback(request: .init(source: .stream(stream), kind: .audio), runtime: runtime)
        let command = try #require(runtime.commands().first)
        #expect(command.id == audio.id)
        #expect(command.stream?.length == stream.length)
        #expect(command.stream?.mime == "audio/mp4")
        #expect(command.commands.first?.op == "create")
        #expect(try JSONEncoder().encode(command).count < 1024)
        let failed = WebVideoPlayback(request: .init(source: .parse("https://video.test/clip.webm"),
            headers: [("Authorization", "secret")], playing: true), runtime: runtime)
        #expect(failed.state.isFailed)
        #expect(failed.createElement() == nil)
        #expect(!failed.canEnterPictureInPicture)
        #expect(failed.addTextTrack("captions.vtt", language: "en", label: nil) == nil)
        #expect(runtime.commands().isEmpty)
    }

    @Test func decodedFramesUseCallbacksAndPauseUploadsNothing() throws {
        let runtime = mounted(), player = video(runtime)
        var uploads: [WebVideoFrame] = []
        let push: (WebVideoFrame, UInt64) -> Result<Void, PhaseErrorMessage> = { frame, _ in
            uploads.append(frame)
            return .success(())
        }
        #expect(player.pull(wake: nil, push: push).active)
        var report = WebVideoReport(id: player.id)
        report.commandSeq = try #require(runtime.commands().first?.commands.last?.seq)
        report.readyState = 2
        report.videoWidth = 32
        report.videoHeight = 24
        report.duration = 2
        report.eventToken = 1
        #expect(runtime.receive(event(report)))
        #expect(player.meta.duration == 2)
        #expect(!player.pull(wake: nil, push: push).active)
        #expect(!player.pull(wake: nil, push: push).active)
        #expect(uploads.count == 1)
        #expect(uploads.first?.elementID == player.id)
        player.send(.play)
        #expect(player.pull(wake: nil, push: push).active)
        let commands = try #require(runtime.commands().first?.commands)
        #expect(commands.contains { $0.op == "requestFrame" })
        #expect(commands.contains { $0.op == "play" })
        report.commandSeq = try #require(commands.last?.seq)
        report.currentTime = 0.3
        report.rvfcToken = 1
        report.rvfcMediaTime = 0.25
        report.paused = false
        #expect(runtime.receive(event(report)))
        #expect(player.pull(wake: nil, push: push).active)
        #expect(player.clip.presentedTime == 0.25)
        #expect(uploads.count == 2)
        #expect(runtime.commands().first?.commands.contains { $0.op == "requestFrame" } == true)
        player.send(.pause)
        #expect(!player.pull(wake: nil, push: push).active)
        #expect(uploads.count == 2)
    }

    @Test func progressDoesNotCallTheSetupWakerOrReplaceItWithTheWindowWaker() throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var total = 0
            func fire() { lock.withLock { total += 1 } }
            var count: Int { lock.withLock { total } }
        }
        let app = Counter(), window = Counter(), slot = WakerSlot()
        slot.set { app.fire() }
        let runtime = mounted()
        let player = WebVideoPlayback(request: .init(source: .parse("https://video.test/clip.webm")),
                                      waker: slot, runtime: runtime)
        _ = player.pull(wake: { window.fire() }) { _, _ in .success(()) }
        var report = WebVideoReport(id: player.id)
        report.commandSeq = try #require(runtime.commands().first?.commands.last?.seq)
        report.readyState = 2
        report.videoWidth = 64
        report.videoHeight = 32
        report.duration = 3
        #expect(runtime.receive(event(report)))
        #expect(app.count == 1)
        player.send(.play)
        report.commandSeq = try #require(runtime.commands().first?.commands.last?.seq)
        report.paused = false
        report.currentTime = 0.25
        report.rvfcToken = 1
        report.rvfcMediaTime = 0.25
        let previous = window.count
        #expect(runtime.receive(event(report)))
        #expect(window.count > previous)
        #expect(app.count == 1)
        let before = player.state.generation
        _ = player.addTextTrack("en.vtt", language: "en", label: nil)
        #expect(player.state.generation == before + 1)
        #expect(app.count == 2)
    }

    @Test func rejectsMisroutedEventsAndStalePlayErrors() throws {
        let runtime = mounted(), player = video(runtime)
        #expect(!runtime.receive(WebVideoPageEvent(id: player.id, kind: "state", fields: [0])))
        #expect(!runtime.receive(WebVideoPageEvent(id: player.id, kind: "unknown")))
        player.send(.play)
        let commands = try #require(runtime.commands().first?.commands)
        let playID = try #require(commands.compactMap { command -> UInt64? in
            if case .play(_, _, let id) = command { return id }
            return nil
        }.last)
        var rejected = WebVideoPageEvent(id: player.id, kind: "playError", name: "NotAllowedError", playID: playID + 1)
        #expect(!runtime.receive(rejected))
        rejected.playID = playID
        #expect(runtime.receive(rejected))
        #expect(!player.state.isPlaying)
        #expect(!player.state.isFailed)
    }

    @Test func acceptsWebVTTURLsRejectsLocalPaths() throws {
        for url in ["", " ", "file:///tmp/x.vtt", " FiLe:/a.vtt ", #"C:\x.vtt"#, "x:/a", #"captions\en.vtt"#] {
            #expect(throws: PhaseErrorMessage.self) { try WebVideo.validateTrackURL(url).get() }
        }
        for url in ["captions/en.vtt", "/vtt/en.vtt", "https://host.test/a.vtt", "blob:hello", "data:text/vtt,WEBVTT"] {
            #expect(try WebVideo.validateTrackURL(" \(url)\n").get() == url)
        }
    }

    @Test func selectionRevisionReplacementAndLateCues() throws {
        let runtime = mounted(), player = video(runtime)
        let en = try #require(player.addTextTrack(" en.vtt ", language: " en ", label: " English "))
        let fr = try #require(player.addTextTrack("fr.vtt", language: "fr", label: " "))
        #expect(en != fr)
        #expect(player.activeTextTrack == en)
        #expect(!player.selectTextTrack(fr + 1))
        #expect(player.selectTextTrack(en))
        #expect(runtime.commands().isEmpty)
        #expect(player.createElement() != nil)
        let initial = try #require(runtime.commands().first)
        #expect(initial.activeTrack == en)
        #expect(initial.tracks?.map(\.label) == ["English", nil])
        #expect(initial.tracks?.map(\.language) == ["en", "fr"])
        let old = try #require(initial.tracks?.first?.revision)
        var cues = WebVideoPageEvent(id: player.id, kind: "cues", trackID: en, revision: old, cues: ["First", "", "Second"])
        #expect(runtime.receive(cues))
        #expect(!runtime.receive(cues))
        #expect(player.activeTextCue == "First\nSecond")
        #expect(player.replaceTextTrack(en, url: "en.vtt", language: "en", label: "English"))
        #expect(runtime.commands().isEmpty)
        #expect(!player.replaceTextTrack(en, url: "file:///tmp/cue", language: "en", label: nil))
        #expect(player.activeTextCues == ["First", "Second"])
        #expect(player.replaceTextTrack(en, url: "new.vtt", language: "en", label: nil))
        #expect(player.activeTextCues.isEmpty)
        #expect(!runtime.receive(cues))
        cues.revision = try #require(runtime.commands().first?.tracks?.first?.revision)
        #expect(cues.revision != old)
        #expect(runtime.receive(cues))
        #expect(player.selectTextTrack(fr))
        #expect(player.activeTextCue == nil)
        #expect(!runtime.receive(cues))
        #expect(player.removeTextTrack(en))
        #expect(!player.removeTextTrack(en))
        #expect(player.activeTextTrack == fr)
        #expect(player.removeTextTrack(fr))
        #expect(player.activeTextTrack == nil)
        let next = try #require(player.addTextTrack("es.vtt", language: "es", label: nil))
        #expect(next > fr)
        #expect(player.activeTextTrack == next)
        player.clearTextTracks()
        #expect(runtime.commands().first?.tracks?.isEmpty == true)
        #expect(player.activeTextTrack == nil)
        #expect(player.selectTextTrack(nil))
        #expect(!player.selectTextTrack(next))
    }

    @Test func pipRequiresAllCapabilitiesAndEventAcknowledgement() throws {
        let runtime = mounted(), player = video(runtime)
        let audio = WebVideoPlayback(request: .init(source: .parse("https://video.test/a.aac"), kind: .audio), runtime: runtime)
        #expect(!audio.canEnterPictureInPicture)
        audio.setPiPNativeCaptions(true)
        #expect(!audio.pipNativeCaptions)
        _ = runtime.commands()
        #expect(player.canEnterPictureInPicture)
        player.setPiPNativeCaptions(true)
        player.requestPiP(true)
        let batch = try #require(runtime.commands().first)
        #expect(batch.requestPiP == true)
        #expect(batch.pipNativeCaptions == true)
        #expect(batch.commands.first?.op == "create")
        #expect(!player.isPictureInPicture)
        let enter = WebVideoPageEvent(id: player.id, kind: "pip", active: true)
        #expect(runtime.receive(enter))
        #expect(!runtime.receive(enter))
        #expect(player.isPictureInPicture)
        player.requestPiP(false)
        #expect(runtime.commands().first?.requestPiP == false)
        #expect(player.isPictureInPicture)
        #expect(runtime.receive(WebVideoPageEvent(id: player.id, kind: "pip", active: false)))
        #expect(!player.isPictureInPicture)
        var report = WebVideoReport(id: player.id)
        report.commandSeq = 1
        var disabled = event(report)
        disabled.disabled = true
        #expect(runtime.receive(disabled))
        #expect(!player.canEnterPictureInPicture)
        runtime.enable([.enabled])
        #expect(!player.canEnterPictureInPicture)
        for active in [false, true] {
            for pip in [false, true] {
                for native in [false, true] {
                    let mode = WebVideo.desiredTrackMode(active: active, inPiP: pip, pipNativeCaptions: native)
                    #expect(mode.rawValue == (!active ? "disabled" : pip && native ? "showing" : "hidden"))
                }
            }
        }
    }

    #if !os(WASI)
    @Test func nonWebPlayerDoesNotCreateBrowserObjects() {
        let player = Player.file(mediaFixtureURL("rgbw.mp4").path)
        #expect(player.jsElement == nil)
        #expect(player.addTextTrack("en.vtt", language: "en") == nil)
        #expect(!player.selectTextTrack(nil))
        #expect(!player.replaceTextTrack(1, url: "new.vtt", language: "en"))
        #expect(!player.removeTextTrack(1))
        player.clearTextTracks()
        #expect(player.activeTextCue == nil)
        #expect(player.activeTextCues.isEmpty)
        player.setPiPNativeCaptions(true)
        #expect(!player.pipNativeCaptions)
        #if !os(macOS)
        #expect(!player.canEnterPictureInPicture)
        player.requestPictureInPicture()
        #expect(!player.isPictureInPicture)
        player.exitPictureInPicture()
        #endif
    }
    #endif
}
