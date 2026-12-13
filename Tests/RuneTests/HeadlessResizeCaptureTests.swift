// crates/rune/src/tooling/headless/capture_tests.rs
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Headless scripted resize", .serialized)
struct HeadlessResizeCaptureTests {
    private struct Output {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        func path(_ name: String) -> String { file(name).path }
        func remove() { try? FileManager.default.removeItem(at: dir) }
        func size(_ name: String) throws -> [Int] {
            let image = try Frame.fromPNG(data: Data(contentsOf: file(name)))
            return [image.width, image.height]
        }
    }

    private func app(_ x: Float = 100, _ y: Float = 80) -> App<Void> {
        App<Void>(size: Vec2(x, y), state: ()) { _, _ in
            el().sizeFull().bg(Color(r: 0, g: 0.5, b: 0.5, a: 1))
        }
    }

    @Test func clampedPhysicalDimensionsAreSaturatingAndNeverZero() {
        func size(_ w: Float, _ h: Float, _ scale: Float, _ limit: Int = 8192) -> [Int] {
            let (w, h) = OffscreenGPURenderer.clampedDimsPx(Vec2(w, h), scale: scale, maxDimension: limit)
            return [w, h]
        }
        #expect(size(100, 80, 1) == [100, 80])
        #expect(size(100, 80, 2) == [200, 160])
        #expect(size(121, 61, 1.5) == [182, 92])
        #expect(size(1, 1, 0.25) == [1, 1])
        #expect(size(0, -50, 2) == [1, 1])
        #expect(size(.nan, -.infinity, 2) == [1, 1])
        #expect(size(.infinity, 5000, 2, 4096) == [4096, 4096])
        #expect(size(10, 10, 1, 0) == [1, 1])
    }

    @Test func snapshotsAndClipUseTheResizedWindowForFixedAndIdleStops() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let output = try Output()
        defer { output.remove() }
        let script = #"[{"t":0.02,"type":"resize","dw":60,"dh":40,"dur":0.05}]"#
        for timing in [["--at", "0.15"], ["--until-idle", "0.1"]] {
            let args = try ToolingArgs.parseChecked(["--gpu", "--scale", "1", "--fps", "60", "--script", script,
                                                     "--snap", output.path("snap.png"),
                                                     "--clip-out", output.path("clip.json")] + timing)
            _ = try HeadlessRunner.run(app(), args: args)
            #expect(try output.size("snap.png") == [160, 120])
            let data = try Data(contentsOf: output.file("clip.json"))
            let clip = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(clip["sizePt"] as? [Int] == [160, 120])
            #expect(clip["pixelSize"] as? [Int] == [160, 120])
        }
    }

    @Test func successiveResizesAtFractionalAndWholeScales() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let output = try Output()
        defer { output.remove() }
        func size(_ script: String, at: String, scale: String) throws -> [Int] {
            let args = try ToolingArgs.parseChecked(["--gpu", "--scale", scale, "--fps", "60", "--script", script,
                                                     "--at", at, "--snap", output.path("snap.png")])
            _ = try HeadlessRunner.run(app(), args: args)
            return try output.size("snap.png")
        }
        let both = #"[{"t":0.02,"type":"resize","dw":60,"dh":40,"dur":0.04},{"t":0.12,"type":"resize","dw":-80,"dh":-30,"dur":0.04}]"#
        #expect(try size(both, at: "0.09", scale: "2") == [320, 240])
        #expect(try size(both, at: "0.20", scale: "2") == [160, 180])
        let fractional = #"[{"t":0.02,"type":"resize","dw":21,"dh":-19,"dur":0.03}]"#
        #expect(try size(fractional, at: "0.12", scale: "1.5") == [182, 92])
        let tiny = #"[{"t":0.02,"type":"resize","dw":-9999,"dh":-9999,"dur":0.02}]"#
        #expect(try size(tiny, at: "0.12", scale: "1") == [1, 1])
    }

    @Test func transparentExpansionPreservesStraightAlphaInQueuedAndImmediateFrames() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let output = try Output()
        defer { output.remove() }
        let script = #"[{"t":0.02,"type":"resize","dw":50,"dh":30,"dur":0.04}]"#
        let sink = CompanionFrameSink()
        let blue = App<Void>(size: Vec2(60, 40), state: ()) { _, _ in
            el().sizeFull().bg(Color(r: 0, g: 0, b: 1, a: 0.5))
        }.transparent().frameSink(sink)
        let args = try ToolingArgs.parseChecked(["--gpu", "--scale", "1", "--fps", "60", "--script", script,
                                                 "--frames", "10", "--at", "0.12", "--snap", output.path("blue.png")])
        let image = try HeadlessRunner.run(blue, args: args).finalFrame
        try #require(image.width == 110 && image.height == 70)
        let i = 4 * (60 * 110 + 100)
        #expect(image.rgba[i + 2] > 200)
        #expect((101..<160).contains(image.rgba[i + 3]))
        #expect(sink.frames.last?.rgba == image.rgba)
    }

    @Test func stripLocksItsInitialSizeWhileTheFramesAndSnapshotResize() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let output = try Output()
        defer { output.remove() }
        let script = #"[{"t":0.05,"type":"resize","dw":40,"dh":30,"dur":0.02},{"t":0.15,"type":"resize","dw":-50,"dh":-40,"dur":0.02}]"#
        let args = try ToolingArgs.parseChecked(["--gpu", "--scale", "1", "--fps", "20", "--script", script,
                                                 "--frames", "6", "--every", "2", "--cols", "3",
                                                 "--out", output.path("frames"), "--strip", output.path("strip.png"),
                                                 "--snap", output.path("end.png")])
        _ = try HeadlessRunner.run(app(80, 60), args: args)
        #expect(try output.size("frames/frame_0000.png") == [80, 60])
        #expect(try output.size("frames/frame_0002.png") == [120, 90])
        #expect(try output.size("frames/frame_0004.png") == [70, 50])
        #expect(try output.size("end.png") == [70, 50])
        #expect(try output.size("strip.png") == [248, 60])
    }
}
