import Foundation
import Testing
@testable import Rune

@Suite struct CaptureViewerRuntimeTests {
    private struct Host {
        var viewer: CaptureViewer
    }

    private func sample() -> Runecap {
        var cap = Runecap()
        cap.identity.viewportPt = SIMD2(320, 240)
        cap.timelineElements = [.init(id: 1, staticName: "Card", initialQ: .init(0, 0, 3_600, 1_600, 1_000))]
        for index in 0..<10 {
            let delta = Runecap.TimelineDelta(id: 1, mask: 1,
                values: .init(Int32(index * 300), 0, 0, 0, 0), jump: index == 3)
            cap.timelineFrames.append(.init(relMS: Double(index - 9) * 16.67, deltas: [delta]))
        }
        cap.semantic.nodes = [.init(id: 1, role: "button", staticName: "Card", rectQ: SIMD4(0, 0, 3_600, 1_600))]
        return cap
    }

    @Test func rendersStageScrubsAndHandlesKeys() throws {
        let viewer = CaptureViewer(bytes: try sample().encoded(), sourceLabel: "demo.runecap")
        let runtime = Runtime<Host>(state: Host(viewer: viewer), viewport: Vec2(1_100, 700),
                                    pixelScale: 1, systemDark: true) { host, _ in host.viewer.view(\.viewer) }
        _ = runtime.frame(at: 0)
        #expect(runtime.state.viewer.loaded?.frame == 3)
        let stage = try #require(runtime.presented("runecap-stage-canvas")?.rect)
        let track = try #require(runtime.presented("runecap-scrub-track")?.rect)
        #expect(stage[2] > 400 && stage[3] > 200 && track[2] > 800)
        runtime.update { host, tx in
            #expect(host.viewer.key(.init(key: .arrowRight), tx: &tx))
            #expect(host.viewer.key(.init(key: .text("2")), tx: &tx))
        }
        _ = runtime.frame(at: 1 / 60)
        #expect(runtime.state.viewer.loaded?.frame == 4)
        #expect(runtime.state.viewer.loaded?.tab == .semantics)
        #expect(runtime.presented("runecap-sem-node-1") != nil)
        let point = Vec2(track[0] + track[2] * 0.86, track[1] + track[3] / 2)
        runtime.pointerDown(at: point, at: 0.04)
        runtime.pointerUp(at: point, at: 0.05)
        _ = runtime.frame(at: 0.06)
        #expect(runtime.state.viewer.loaded?.frame == 8)
        runtime.update { host, tx in
            #expect(host.viewer.key(.init(key: .space), tx: &tx))
            #expect(!host.viewer.poll(tx.clock, tx: &tx))
            #expect(host.viewer.poll(tx.clock + 1 / 200, tx: &tx))
        }
        #expect(runtime.state.viewer.loaded?.frame == 9)
        var zero = sample()
        zero.timelineFrames.removeAll()
        let bytes = try zero.encoded()
        runtime.update { host, tx in host.viewer.dispatch(.loadBytes(bytes), tx: &tx) }
        _ = runtime.frame(at: 0.10)
        #expect(runtime.presented("runecap-banner-rewind-off") != nil)
        #expect(runtime.presented("runecap-timeline-empty") != nil)
        #expect(runtime.presented("runecap-scrub-track") == nil)
    }

    #if !os(WASI)
    @Test func boundedFileInputReportsBadAndTruncatedBundles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".runecap")
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = try sample().encoded()
        try Data(bytes).write(to: url)
        var viewer = CaptureViewer()
        viewer.open(url)
        #expect(viewer.loaded?.sourceLabel == url.lastPathComponent)
        #expect(throws: RunecapError.self) { try Runecap.read(from: url, maxBytes: 128) }
        try Data(bytes.dropLast()).write(to: url)
        viewer.open(url)
        guard case .error(_, let message) = viewer.state else {
            Issue.record("Truncated files must display a load error")
            return
        }
        #expect(message.contains("payload"))
        try Data(bytes + [123]).write(to: url)
        #expect(throws: RunecapError.self) { try Runecap.read(from: url) }
    }
    #endif
}
