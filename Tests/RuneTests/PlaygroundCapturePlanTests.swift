import Foundation
import Testing
@testable import Rune

@Suite("Playground capture plan schema and CLI")
struct PlaygroundCapturePlanTests {
    private func parse(_ json: String) throws -> PlaygroundCapturePlan {
        try PlaygroundCapturePlan(data: Data(json.utf8))
    }

    private var defaults: PlaygroundCapturePlan.Defaults {
        .init(size: Vec2(800, 600), stage: Vec2(800, 600), scale: 3, dark: false,
              reduceMotion: true, reduceTransparency: true, increaseContrast: false, textScale: 1.4,
              at: 0.25, fps: 40, wholeWindow: true, settle: true, timeScale: 1, crop: .key("badge"))
    }

    @Test func schemaAndPairedTimes() throws {
        let shots = try parse(#"""
        [
            {"story":"Motion/Slide", "variant":"Big", "theme":"light", "stage":"840x900",
             "scale":1.5, "prefer":"reduce-motion, increase-contrast", "text_scale":1.25,
             "at":0.5, "fps":30, "crop":"puck", "whole_window":false, "settle":true,
             "out":"gallery/slide-big-light.png"},
            {"story":"Cards/Hero", "variant":2, "theme":"dark", "size":[1200,720],
             "prefer":["reduce-transparency"], "text_scale":10, "crop":[10,20,100,50], "out":"hero.png"},
            {"story":"Motion/Pulse", "variant":null, "theme":null, "stage":[400,300],
             "prefer":{"reduce_motion":false, "increase_contrast":true}, "crop":"4, 8, 32, 16",
             "at":[0.6,0,0.3], "out":["p2.png","p0.png","p1.png"]}
        ]
        """#).shots
        try #require(shots.count == 5)
        let first = shots[0]
        #expect(first.index == 0 && first.story == "Motion/Slide")
        #expect(first.variant == "Big" && first.dark == false)
        #expect(first.sizing == .stage(Vec2(840, 900)) && first.scale == 1.5)
        #expect(first.prefer == HeadlessPreferences(reduceMotion: true, increaseContrast: true))
        #expect(first.textScale == 1.25 && first.at == 0.5 && first.fps == 30)
        #expect(first.crop == .key("puck") && first.wholeWindow == false && first.settle == true)
        #expect(first.output == "gallery/slide-big-light.png")
        let hero = shots[1]
        #expect(hero.index == 1 && hero.variant == "2" && hero.dark == true)
        #expect(hero.sizing == .window(Vec2(1200, 720)))
        #expect(hero.prefer == HeadlessPreferences(reduceTransparency: true))
        #expect(hero.textScale == 5 && hero.crop == .rect([10, 20, 100, 50]))
        #expect(shots[2...].map(\.index) == [2, 2, 2])
        #expect(shots[2...].map(\.at) == [0, 0.3, 0.6])
        #expect(shots[2...].map(\.output) == ["p0.png", "p1.png", "p2.png"])
        #expect(shots[2].sizing == .stage(Vec2(400, 300)))
        #expect(shots[2].crop == .rect([4, 8, 32, 16]))
        #expect(shots[2].prefer == HeadlessPreferences(reduceMotion: false, increaseContrast: true))
    }

    @Test func defaultsDoNotLeakAcrossShots() throws {
        let shots = try parse(#"""
        [
          {"story":"A", "out":"a.png", "prefer":{"reduce_motion":false}, "text_scale":0.5, "size":"640x480"},
          {"story":"B", "out":"b.png"}
        ]
        """#).resolve(defaults)
        try #require(shots.count == 2)
        #expect(!shots[0].reduceMotion && shots[0].reduceTransparency && !shots[0].increaseContrast)
        #expect(shots[0].textScale == 0.5 && shots[0].sizing == .window(Vec2(640, 480)))
        for shot in shots {
            #expect(shot.targetFrame == 10 && shot.crop == .key("badge"))
            #expect(!shot.dark && shot.wholeWindow && shot.settle && shot.scale == 3)
        }
        #expect(shots[1].reduceMotion && shots[1].reduceTransparency && !shots[1].increaseContrast)
        #expect(shots[1].textScale == 1.4 && shots[1].sizing == .inherited)
        #expect(PlaygroundCapturePlan.outputPath("a.png") == "./a.png")
        #expect(PlaygroundCapturePlan.outputPath("shots/a.png") == "shots/a.png")
    }

    @Test func invalidInputs() throws {
        let cases: [(String, String)] = [
            ("", "invalid --plan JSON"),
            ("{not json", "invalid --plan JSON"),
            ("{}", "non-empty array"),
            ("123", "non-empty array"),
            ("[]", "at least one shot"),
            ("[42]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"theem\":\"dark\"}]", "unknown field"),
            ("[{\"out\":\"a.png\"}]", "\"story\""),
            ("[{\"story\":\"\",\"out\":\"a.png\"}]", "\"story\""),
            ("[{\"story\":\"   \",\"out\":\"a.png\"}]", "\"story\""),
            ("[{\"story\":1,\"out\":\"a.png\"}]", "\"story\""),
            ("[{\"story\":\"A\"}]", "\"out\""),
            ("[{\"story\":\"A\",\"out\":\"\"}]", "\"out\""),
            ("[{\"story\":\"A\",\"out\":\"  \"}]", "\"out\""),
            ("[{\"story\":\"A\",\"out\":\"a\\u0000b.png\"}]", "\"out\""),
            ("[{\"story\":\"A\",\"out\":7}]", "\"out\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"variant\":\"\"}]", "\"variant\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"variant\":\"  \"}]", "\"variant\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"variant\":0}]", "\"variant\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"variant\":-2}]", "\"variant\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"variant\":1.5}]", "\"variant\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"variant\":true}]", "\"variant\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"size\":\"800x600\",\"stage\":\"400x300\"}]", "conflicts"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"size\":\"0x600\"}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"size\":\"bad\"}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"size\":[800]}]", "\"size\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"size\":[800,-1]}]", "\"size\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"stage\":[0,100]}]", "\"stage\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"stage\":[1e40,100]}]", "\"stage\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"theme\":\"sepia\"}]", "\"theme\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"theme\":\"\"}]", "\"theme\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"theme\":true}]", "\"theme\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"prefer\":\"\"}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"prefer\":\"unknown\"}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"prefer\":[\"reduce-motion,increase-contrast\"]}]", "\"prefer\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"prefer\":{\"bad\":true}}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"prefer\":{\"reduce_motion\":\"yes\"}}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"prefer\":123}]", "\"prefer\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"text_scale\":0}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"text_scale\":-1.2}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"text_scale\":1e40}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"text_scale\":\"1.2\"}]", "shot #0"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"at\":-0.1}]", "\"at\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"at\":999999}]", "\"at\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"at\":\"0.5\"}]", "\"at\""),
            ("[{\"story\":\"A\",\"out\":[],\"at\":[]}]", "must not be empty"),
            ("[{\"story\":\"A\",\"out\":[\"a.png\"],\"at\":[0.0,0.5]}]", "must match"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"at\":[0.0,0.5]}]", "must be an array"),
            ("[{\"story\":\"A\",\"out\":[\"a.png\",\"b.png\"],\"at\":0.5}]", "matching \"at\" array"),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"crop\":\"\"}]", "\"crop\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"crop\":\"1,2,3\"}]", "\"crop\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"crop\":\"0,0,0,10\"}]", "\"crop\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"crop\":\"-1,0,10,10\"}]", "\"crop\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"crop\":[0,0,10,-5]}]", "\"crop\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"crop\":[1,2]}]", "\"crop\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"scale\":0}]", "\"scale\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"scale\":-2}]", "\"scale\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"scale\":1e40}]", "\"scale\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"whole_window\":\"yes\"}]", "\"whole_window\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"settle\":1}]", "\"settle\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"fps\":0}]", "\"fps\""),
            ("[{\"story\":\"A\",\"out\":\"a.png\",\"fps\":50000}]", "\"fps\""),
        ]
        for (input, expected) in cases {
            do {
                _ = try parse(input)
                Issue.record("Accepted invalid input \(input)")
            } catch {
                #expect(error.localizedDescription.contains(expected), "input=\(input) error=\(error.localizedDescription)")
            }
        }
        let huge = try parse(#"[{"story":"A","out":"a.png","at":10000,"fps":1000}]"#)
        do {
            _ = try huge.resolve(defaults)
            Issue.record("Unbounded frame count accepted")
        } catch {
            #expect(error.localizedDescription.contains("frame limit"))
        }
    }

    @Test func flags() throws {
        let plan = try ToolingArgs.parseChecked(["--plan", "-", "--stage", " 800 X 600 ", "--crop", "a", "--settle"])
        #expect(plan.planPath == "-" && plan.isHeadlessRequested && plan.stageSize == Vec2(800, 600))
        let stories = try ToolingArgs.parseChecked(["--list-stories", "--json"])
        #expect(stories.listStories && stories.isHeadlessRequested && stories.listStoriesPath == nil)
        #expect(try ToolingArgs.parseChecked(["--list-stories", "out.json"]).listStoriesPath == "out.json")
        let clip = try ToolingArgs.parseChecked(["--playground", "Page", "--stage-only", "--frames", "12"])
        #expect(clip.hasPlayground && clip.stageOnly && clip.frameCount == 12)
        let alternatives = [
            ["--playground"], ["--variant", "1"], ["--snap", "a"], ["--video", "a"], ["--script", "[]"],
            ["--tree", "tree"], ["--trace", "t"], ["--out", "dir"], ["--strip", "strip.png"],
            ["--html", "index.html"], ["--list-scenes"], ["--list-windows"], ["--list-stories"],
            ["--at", "mark:x"], ["--at", "-1"], ["--at", "NaN"], ["--at", "xx"], ["--theme", "other"],
            ["--start", "mark:x"], ["--frames", "12"], ["--duration", "2"], ["--realtime"], ["--native"],
        ]
        let badFlags = [
            ["--plan"], ["--plan", ""], ["--stage", "120x60"], ["--playground", "--stage", "7xNaN"],
            ["--playground", "--stage", "640x480", "--size", "1x1"], ["--playground", "--stage-only"],
            ["--stage-only", "--frames", "8"], ["--playground", "--stage-only", "--whole-window", "--snap", "a"],
            ["--desktop", "desk", "--list-stories"],
        ]
        for argv in badFlags + alternatives.map({ ["--plan", "-"] + $0 }) {
            #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked(argv) }
        }
    }
}
