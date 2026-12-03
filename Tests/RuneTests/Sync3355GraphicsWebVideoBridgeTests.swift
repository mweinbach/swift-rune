import Foundation
import XCTest
@testable import Rune

/// The Swift half of upstream's `DomMediaHost` (`dad596564`): the `WebVideoCommand` /
/// `WebVideoReport` protocol, `WebVideoBridgeHost`, `WebVideoClip` and `WebVideoRegistry`.
final class Sync3355GraphicsWebVideoBridgeTests: XCTestCase {
    private func report(_ id: UInt32, ack: UInt64, _ body: (inout WebVideoReport) -> Void = { _ in }) -> WebVideoReport {
        var r = WebVideoReport(id: id)
        r.commandSeq = ack
        body(&r)
        return r
    }

    func testCommandJSONRoundTripsWithOpDiscriminator() throws {
        let commands: [WebVideoCommand] = [
            .create(id: 7, seq: 1, kind: .video, url: "clip.mp4", muted: true, volume: 1),
            .remove(id: 7, seq: 2), .setMuted(id: 7, seq: 3, muted: false), .setVolume(id: 7, seq: 4, volume: 0.5),
            .seek(id: 7, seq: 5, at: 6, fast: true), .setRate(id: 7, seq: 6, rate: 1.5),
            .play(id: 7, seq: 7, playId: 3), .pause(id: 7, seq: 8), .setCurrentTime(id: 7, seq: 9, at: 0),
            .requestFrame(id: 7, seq: 10), .cancelFrame(id: 7, seq: 11),
        ]
        let data = try JSONEncoder().encode(commands)
        XCTAssertEqual(try JSONDecoder().decode([WebVideoCommand].self, from: data), commands)
        let first = try JSONSerialization.jsonObject(with: JSONEncoder().encode(commands[0])) as? [String: Any]
        XCTAssertEqual(first?["op"] as? String, "create")
        XCTAssertEqual(first?["kind"] as? String, "video")
        XCTAssertEqual(commands.map(\.op), ["create", "remove", "muted", "volume", "seek", "rate", "play", "pause",
                                            "currentTime", "requestFrame", "cancelFrame"])
        XCTAssertThrowsError(try JSONDecoder().decode(WebVideoCommand.self, from: Data(#"{"op":"nope","id":1,"seq":1}"#.utf8)))
    }

    func testReportFieldsRoundTripNaNAndInfinity() {
        var r = WebVideoReport(id: 3)
        r.commandSeq = 9
        r.readyState = 2
        r.duration = .infinity
        r.videoWidth = 1280
        r.videoHeight = 720
        r.currentTime = 1.5
        r.seeking = true
        r.paused = false
        r.error = (4, "nope")
        r.rvfcToken = 5
        r.rvfcMediaTime = 1.25
        r.eventToken = 2
        XCTAssertEqual(r.fields.count, WebVideoReport.fieldCount)
        let back = WebVideoReport(fields: r.fields, errorMessage: "nope")
        XCTAssertEqual(back, r)
        XCTAssertEqual(back?.duration, .infinity)
        let fresh = WebVideoReport(fields: WebVideoReport(id: 1).fields)
        XCTAssertEqual(fresh?.duration.isNaN, true)
        XCTAssertNil(fresh?.rvfcMediaTime)
        XCTAssertNil(fresh?.error)
        XCTAssertNil(WebVideoReport(fields: [1, 2, 3]))
    }

    func testElementConfigMirrorsUpstream() {
        XCTAssertEqual(WebVideoElementConfig.crossOrigin, "anonymous")
        XCTAssertEqual(WebVideoElementConfig.preload, "metadata")
        XCTAssertEqual(WebVideoElementConfig.loadTimeoutMilliseconds, 30_001)
        let video = WebVideoElementConfig.events(for: .video)
        XCTAssertEqual(video.filter(\.marksFrame).map(\.name), ["loadeddata", "seeked", "resize"])
        XCTAssertEqual(video.count, 10)
        let audio = WebVideoElementConfig.events(for: .audio)
        XCTAssertTrue(audio.allSatisfy { !$0.marksFrame })
        XCTAssertFalse(audio.contains { $0.name == "loadeddata" || $0.name == "resize" })
        XCTAssertEqual(WebVideoElementConfig.fallbackRate(16), 4)
        XCTAssertEqual(WebVideoElementConfig.fallbackRate(0.1), 0.25)
        XCTAssertEqual(WebVideoElementConfig.elementVolume(2), 1)
        XCTAssertEqual(WebVideoElementConfig.elementVolume(-1), 0)
    }

    func testWebVideoFrameValidatesSize() {
        guard case .success(let f) = WebVideoFrame.make(elementID: 2, width: 1920, height: 1080) else { return XCTFail() }
        XCTAssertEqual(f.width, 1920)
        for (w, h) in [(0, 10), (10, 0), (16_385, 10), (10, 16_385)] as [(UInt32, UInt32)] {
            guard case .failure(let e) = WebVideoFrame.make(elementID: 1, width: w, height: h) else { return XCTFail("\(w)x\(h)") }
            XCTAssertEqual(e.message, "video size must be 1..16384")
        }
    }

    func testBridgeHostReadsReflectUnacknowledgedCommands() {
        var host = WebVideoBridgeHost(id: 4, rvfcSupported: true)
        XCTAssertEqual(host.item(kind: .video), .loading)
        _ = host.createElement(url: "a.mp4", kind: .video, muted: true, volume: 3)
        XCTAssertEqual(host.takeCommands(), [.create(id: 4, seq: 1, kind: .video, url: "a.mp4", muted: true, volume: 1)])
        XCTAssertTrue(host.ingest(report(4, ack: 1) {
            $0.readyState = 2; $0.duration = 8; $0.videoWidth = 4; $0.videoHeight = 4; $0.currentTime = 3; $0.ended = true
        }))
        XCTAssertEqual(host.item(kind: .video), .ready)
        XCTAssertEqual(host.meta(kind: .video)?.duration, 8)
        XCTAssertTrue(host.ended)

        // Right after `currentTime = at`, the DOM reports seeking, not ended, at the target.
        host.seek(to: 6, exact: false)
        XCTAssertEqual(host.takeCommands(), [.seek(id: 4, seq: 2, at: 6, fast: true)])
        XCTAssertTrue(host.seeking)
        XCTAssertFalse(host.ended)
        XCTAssertEqual(host.currentTime, 6)
        // A report from before the page applied the seek doesn't undo that.
        host.ingest(report(4, ack: 1) { $0.readyState = 2; $0.currentTime = 3 })
        XCTAssertTrue(host.seeking)
        XCTAssertEqual(host.currentTime, 6)
        host.ingest(report(4, ack: 2) { $0.readyState = 2; $0.currentTime = 5.9; $0.seeking = false })
        XCTAssertFalse(host.seeking)
        XCTAssertEqual(host.currentTime, 5.9)

        // A stale report for a dropped predecessor is ignored by the recreated element.
        host.dropElement()
        XCTAssertFalse(host.hasElement)
        _ = host.createElement(url: "a.mp4", kind: .video, muted: true, volume: 1)
        XCTAssertEqual(host.takeCommands().map(\.op), ["remove", "create"])
        XCTAssertFalse(host.ingest(report(4, ack: 2) { $0.readyState = 4 }))
        XCTAssertFalse(host.ingest(report(5, ack: 9)), "another element's report")
        XCTAssertEqual(host.item(kind: .video), .loading)
    }

    func testBridgeHostPlayPauseAndPrimeGenerations() {
        var host = WebVideoBridgeHost(id: 1, rvfcSupported: false)
        _ = host.createElement(url: "s.m4a", kind: .audio, muted: false, volume: 1)
        _ = host.takeCommands()
        host.primePlay(rate: 1)
        host.primePlay(rate: 1)
        XCTAssertEqual(host.takeCommands(), [.setRate(id: 1, seq: 2, rate: 1), .play(id: 1, seq: 3, playId: 1)],
                       "priming plays once")
        XCTAssertTrue(host.isCurrentPlay(1))
        host.cancelPrimePlay()
        XCTAssertEqual(host.takeCommands(), [.pause(id: 1, seq: 4)])
        XCTAssertFalse(host.isCurrentPlay(1), "a cancelled prime's rejection is stale")

        host.setRate(1.5)
        XCTAssertEqual(host.takeCommands(), [.setRate(id: 1, seq: 5, rate: 1.5), .play(id: 1, seq: 6, playId: 3)])
        host.setRate(2)
        XCTAssertEqual(host.takeCommands(), [.setRate(id: 1, seq: 7, rate: 2)], "already playing: no second play()")
        host.setRate(0)
        XCTAssertEqual(host.takeCommands(), [.pause(id: 1, seq: 8)])
        host.restart(rate: 1)
        XCTAssertEqual(host.takeCommands(), [.setCurrentTime(id: 1, seq: 9, at: 0), .setRate(id: 1, seq: 10, rate: 1),
                                             .play(id: 1, seq: 11, playId: 5)])
        XCTAssertEqual(host.currentTime, 0)
        // Audio never arms rVFC and never pushes frames.
        host.armVideoFrame()
        XCTAssertTrue(host.takeCommands().isEmpty)
    }

    func testClipDrivesVideoThroughTheBridgeWithZeroPausedUploads() {
        let clip = WebVideoClip(id: 9, source: .parse("https://cdn.example.com/demo.mp4"), kind: .video, rvfcSupported: true)
        var pushed: [(WebVideoFrame, UInt64)] = []
        let push: (WebVideoFrame, UInt64) -> Result<Void, PhaseErrorMessage> = { pushed.append(($0, $1)); return .success(()) }

        XCTAssertTrue(clip.created())
        XCTAssertTrue(clip.pull(now: 0, push: push))
        XCTAssertEqual(clip.takeCommands().first?.op, "create")
        XCTAssertEqual(clip.state, .loading)
        XCTAssertEqual(clip.due(now: 0), VideoPhases.loadPatienceSeconds)

        clip.ingest(report(9, ack: 99) { $0.readyState = 2; $0.duration = 10; $0.videoWidth = 64; $0.videoHeight = 32; $0.eventToken = 1 })
        XCTAssertFalse(clip.pull(now: 0.05, push: push))
        XCTAssertEqual(clip.state, .ready)
        XCTAssertEqual(pushed.count, 1)
        XCTAssertEqual(pushed.first?.0, try? WebVideoFrame.make(elementID: 9, width: 64, height: 32).get())
        XCTAssertEqual(clip.presentedTime, 0)
        XCTAssertFalse(clip.pull(now: 0.1, push: push))
        XCTAssertEqual(pushed.count, 1, "paused pulls upload nothing")
        _ = clip.takeCommands()

        clip.send(.play)
        XCTAssertTrue(clip.pull(now: 0.12, push: push))
        let cmds = clip.takeCommands()
        XCTAssertTrue(cmds.contains { if case .play = $0 { return true } else { return false } })
        XCTAssertTrue(cmds.contains { $0.op == "requestFrame" })
        XCTAssertNotNil(clip.due(now: 0.12))
        XCTAssertEqual(clip.liveTime(live: true), 0)
        XCTAssertNil(clip.liveTime(live: false))

        // Autoplay policy rejects play(): the clip pauses so a later gesture can retry.
        XCTAssertFalse(clip.playRejected(playId: 99, name: "NotAllowedError", message: ""), "stale play id")
        let playId: UInt64 = cmds.compactMap { if case .play(_, _, let p) = $0 { return p } else { return nil } }.last ?? 0
        XCTAssertTrue(clip.playRejected(playId: playId, name: "NotAllowedError", message: ""))
        XCTAssertEqual(clip.state, .ready)
    }

    func testClipHeadersFailBeforeAnyElementAndProbeDecodeUnsupported() {
        let clip = WebVideoClip(id: 1, source: .parse("https://x.test/a.mp4"),
                                headers: [(name: "Authorization", value: "secret")], kind: .video, rvfcSupported: true)
        XCTAssertFalse(clip.created())
        guard case .failed(let m) = clip.state else { return XCTFail() }
        XCTAssertTrue(m.contains("header"))
        XCTAssertFalse(clip.pull(now: 0) { _, _ in .success(()) })
        XCTAssertTrue(clip.takeCommands().isEmpty)

        guard case .failure(let p) = WebVideoClip.probe(.parse("https://x.test/a.mp4"), headers: []) else { return XCTFail() }
        XCTAssertEqual(p.message, "headless media probing isn't supported on web")
        guard case .failure(let d) = WebVideoClip.decode(.parse("file:///a.mp4"), headers: []) else { return XCTFail() }
        XCTAssertTrue(d.message.contains("file://"))
    }

    func testRegistryRoutesReportsAndEnablesAudio() {
        WebVideoRegistry.reset()
        defer { WebVideoRegistry.reset() }
        let id = WebVideoRegistry.nextID()
        let audio = WebVideoClip(id: id, source: .file(URL(fileURLWithPath: "sounds/tap.m4a")), kind: .audio,
                                 control: VideoPhases.PhaseControl(kind: .audio, muted: false), rvfcSupported: false)
        WebVideoRegistry.register(audio, now: 0, playbackEnabled: false)
        XCTAssertTrue(WebVideoRegistry.takeCommands().isEmpty, "playback not yet enabled")
        WebVideoRegistry.enable(now: 0)
        XCTAssertEqual(WebVideoRegistry.takeCommands().first?.op, "create")
        XCTAssertTrue(WebVideoRegistry.ingest(report(id, ack: 1) { $0.readyState = 1; $0.duration = 2 }, now: 0.1))
        XCTAssertEqual(audio.state, .ready)
        XCTAssertFalse(WebVideoRegistry.ingest(report(id &+ 100, ack: 1), now: 0.1))
        XCTAssertNotEqual(WebVideoRegistry.nextID(), id)
    }
}
