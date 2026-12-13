import Foundation
import RuneRef
import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif

@Suite("Headless playground gallery", .serialized)
struct PlaygroundPlanRunnerTests {
    private struct Gallery {
        var x: Float = 0
        var size: Float = 0
    }
    private struct Counter {
        var ticks = 0
        var big = false
    }
    private final class Counts {
        var app = 0
        var owned = 0
    }

    private func app(_ counts: Counts = Counts()) -> App<Gallery> {
        let own = Story(path: "Own/Counter", {
            counts.owned += 1
            return Counter()
        }, { state, cx in
            let width: Float = state.big ? 44 : 22
            let bg = state.ticks > 0 ? Color(r: 0.1, g: 0.85, b: 0.3, a: 1)
                : (cx.systemDark ? Color(r: 0.2, g: 0.2, b: 0.6, a: 1) : Color(r: 0.85, g: 0.85, b: 0.95, a: 1))
            return el().key("own-root").wFull().hFull().bg(bg)
                .child(el().key("own-dot").size(width, width).bg(Color(r: 0.9, g: 0.2, b: 0.2, a: 1)))
        })
        .stage(.fill)
        .variant("Compact") { p, _ in p.big = false }
        .variant("Large") { p, _ in p.big = true }
        .trigger("r", "Tick") { _, play in play.after(0.2) { p, _ in p.ticks += 1 } }

        let pg = PlaygroundHost<Gallery>()
            .enabled(true).stage("Slide", .fill).stage("Card", .fill)
            .widths(load: { (220, 280) }, save: { _, _ in })
            .triggerPlay("Slide", key: "r", label: "Move") { _, play in play.after(0.25) { s, _ in s.x = 64 } }
            .variant("Slide", name: "Small") { s, _ in s.size = 20 }
            .variant("Slide", name: "Big") { s, _ in s.size = 40 }
            .story(own)

        let view: (Gallery, inout Cx<Gallery>) -> El<Gallery> = { s, cx in
            let bg = cx.systemDark ? Color(r: 0.1, g: 0.12, b: 0.18, a: 1) : Color(r: 0.94, g: 0.95, b: 0.98, a: 1)
            let fill = cx.systemReducedMotion() ? oklch(0.72, 0.18, 250)
                : cx.systemIncreasedContrast() ? Color(r: 1, g: 1, b: 0, a: 1) : oklch(0.65, 0.2, 30)
            let size = s.size * cx.systemTextScale()
            return el().key("gallery-stage-root").wFull().hFull().bg(bg)
                .child(el().key("puck").absolute(x: s.x, y: 12).size(size, size).bg(fill))
        }
        return App("plan", size: Vec2(960, 240), init: { Gallery() }, view: view)
            .scene("Motion/Slide") { s, _ in s.size = 20 }
            .scene("Static/Card") { s, _ in s.x = 8; s.size = 30 }
            .initState { counts.app += 1; return Gallery() }
            .playground(pg)
    }

    private func directory() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("rune-plan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    @Test func discoverySkipsInitialization() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("nested/stories.json")
        let counts = Counts()
        let args = try ToolingArgs.parseChecked(["--list-stories", path.path])
        _ = try HeadlessRunner.run(app(counts), args: args)
        let rows = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [[String: Any]])
        #expect(rows.count == 3)
        let slide = try #require(rows.first { $0["path"] as? String == "Motion/Slide" })
        #expect(slide["group"] as? String == "Motion" && slide["name"] as? String == "Slide")
        #expect(slide["layout"] as? String == "fill" && slide["frame"] is NSNull)
        #expect(slide["variants"] as? [String] == ["Small", "Big"])
        #expect(slide["triggers"] as? [[String]] == [["r", "Move"]])
        #expect(slide["hasTriggers"] as? Bool == true && slide["isLivePage"] as? Bool == false)
        #expect(slide["sideKeys"] as? Bool == false)
        let owned = try #require(rows.first { $0["path"] as? String == "Own/Counter" })
        #expect(owned["variants"] as? [String] == ["Compact", "Large"])
        #expect(owned["triggers"] as? [[String]] == [["r", "Tick"]])
        let disabled = app(counts).playground(PlaygroundHost<Gallery>().enabled(false))
        _ = try HeadlessRunner.run(disabled, args: args)
        let empty = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [Any])
        #expect(empty.isEmpty && counts.app == 0 && counts.owned == 0)
    }

    @Test func validateEntirePlanBeforeAnyWrites() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("nope.json")
        let a = root.appendingPathComponent("a.png")
        let b = root.appendingPathComponent("b.png")
        let args = try ToolingArgs.parseChecked(["--plan", path.path])
        func check(_ app: App<Gallery>, _ needles: [String]) {
            do {
                _ = try HeadlessRunner.run(app, args: args)
                Issue.record("Invalid capture started")
            } catch {
                for needle in needles { #expect(error.localizedDescription.contains(needle)) }
            }
            #expect(!FileManager.default.fileExists(atPath: a.path))
            #expect(!FileManager.default.fileExists(atPath: b.path))
        }
        check(app(), ["nope.json"])
        let first = ["story": "Motion/Slide", "variant": "Big", "out": a.path]
        try JSONSerialization.data(withJSONObject: [first]).write(to: path)
        check(app().playground(PlaygroundHost<Gallery>().enabled(false)), ["App.playground"])
        for (bad, message) in [(["story": "Missing", "out": b.path], "no story"),
                               (["story": "Motion/Slide", "variant": "Giant", "out": b.path], "no variant")] {
            try JSONSerialization.data(withJSONObject: [first, bad]).write(to: path)
            check(app(), ["shot #1", message])
        }
    }

    @Test func galleryReusesOnlyForwardFrames() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = root.appendingPathComponent("plan.json")
        func file(_ name: String) -> URL { root.appendingPathComponent(name + ".png") }
        let slide = "Motion/Slide", card = "Static/Card", own = "Own/Counter"
        let shots: [[String: Any]] = [
            ["story": slide, "stage": "320x200", "scale": 2, "fps": 20, "theme": "dark",
             "at": [0.4, 0], "out": [file("nested/t1").path, file("nested/t0").path]],
            ["story": slide, "stage": "320x200", "scale": 2, "fps": 20, "theme": "dark", "at": 0, "out": file("back").path],
            ["story": slide, "stage": "320x200", "scale": 2, "theme": "light", "out": file("light").path],
            ["story": slide, "stage": [300, 180], "scale": 1, "variant": "Big", "text_scale": 1.5,
             "crop": "puck", "out": file("big").path],
            ["story": slide, "stage": [300, 180], "scale": 2, "crop": "puck", "out": file("default").path],
            ["story": card, "stage": "240x160", "scale": 1, "prefer": "reduce-motion", "out": file("reduced").path],
            ["story": card, "stage": "240x160", "scale": 1, "out": file("reset").path],
            ["story": card, "stage": "240x160", "scale": 1, "crop": [0, 0, 50, 40], "out": file("rect").path],
            ["story": card, "stage": "240x160", "scale": 1, "whole_window": true, "out": file("whole").path],
            ["story": own, "stage": "200x120", "scale": 1, "variant": 2, "fps": 20, "at": 0, "out": file("own0").path],
            ["story": own, "stage": "200x120", "scale": 1, "variant": 2, "fps": 20, "at": 0.3, "out": file("own1").path],
            ["story": own, "stage": "200x120", "scale": 1, "fps": 20, "at": 0, "out": file("fresh").path],
        ]
        try JSONSerialization.data(withJSONObject: shots).write(to: plan)
        let counts = Counts()
        let args = try ToolingArgs.parseChecked(["--force-cpu", "--plan", plan.path])
        let result = try HeadlessRunner.run(app(counts), args: args)
        #expect(counts.app == 1)
        #expect(counts.owned == 2)
        #expect(result.frameCount == 23)
        func bytes(_ name: String) throws -> Data { try Data(contentsOf: file(name)) }
        for (key, width, height) in [("nested/t0", 640, 400), ("nested/t1", 640, 400), ("big", 60, 60),
                                      ("default", 40, 40), ("rect", 50, 40), ("whole", 742, 160)] {
            let image = try Frame.fromPNG(data: bytes(key))
            #expect(image.width == width && image.height == height, "\(key) was \(image.width)×\(image.height)")
        }
        let t0 = try bytes("nested/t0")
        let t1 = try bytes("nested/t1")
        #expect(t0 != t1)
        #expect(try t0 == bytes("back"))
        #expect(try t0 != bytes("light"))
        #expect(try bytes("reduced") != bytes("reset"))
        #expect(try bytes("own0") != bytes("own1"))
        #expect(try bytes("own1") != bytes("fresh"))

        let single = try ToolingArgs.parseChecked(["--force-cpu", "--playground", slide, "--stage", "320x200",
            "--scale", "2", "--fps", "20", "--theme", "dark", "--at", "0.4", "--snap", file("single").path])
        _ = try HeadlessRunner.run(app(), args: single)
        #expect(try t1 == bytes("single"))
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    private final class Tint: Compositor {
        typealias State = Gallery
        var calls = 0
        func render(frame: CompositorFrame<State>) {
            calls += 1
            #if canImport(Metal)
            guard let target = frame.targetTexture, let command = frame.commandBuffer else {
                Issue.record("Missing plan target")
                return
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0.8, blue: 0.4, alpha: 1)
            command.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            #else
            guard let target = frame.openGL, let set = target.resolve("glClearColor"),
                  let clear = target.resolve("glClear") else {
                Issue.record("Missing plan target")
                return
            }
            unsafeBitCast(set, to: (@convention(c) (Float, Float, Float, Float) -> Void).self)(0, 0.8, 0.4, 1)
            unsafeBitCast(clear, to: (@convention(c) (UInt32) -> Void).self)(0x4000)
            #endif
        }
    }

    @Test func gpuCompositorSpansShots() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = root.appendingPathComponent("plan.json")
        let a = root.appendingPathComponent("a.png")
        let b = root.appendingPathComponent("b.png")
        let shots: [[String: Any]] = [
            ["story": "Motion/Slide", "stage": "120x80", "scale": 1, "out": a.path],
            ["story": "Static/Card", "stage": "160x90", "scale": 1, "out": b.path],
        ]
        try JSONSerialization.data(withJSONObject: shots).write(to: plan)
        let tint = Tint()
        var args = try ToolingArgs.parseChecked(["--plan", plan.path])
        args.requireGPU = true
        _ = try HeadlessRunner.run(app().compositor(tint), args: args)
        #expect(tint.calls == 2)
        let first = try Frame.fromPNG(data: Data(contentsOf: a))
        let second = try Frame.fromPNG(data: Data(contentsOf: b))
        #expect(first.width == 120 && first.height == 80)
        #expect(second.width == 160 && second.height == 90)
        let pixel = first.pixel(x: 10, y: 10)
        #expect(pixel.y > 180 && pixel.x < 20)
    }
    #endif
}
