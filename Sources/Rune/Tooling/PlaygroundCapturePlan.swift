import Foundation

/// Per-shot settings remain optional until the runtime has applied the
/// app's environment. Every shot inherits from that baseline independently.
struct PlaygroundCapturePlan {
    static let maximumFPS: Double = 10_000
    static let maximumFrames: Double = 1_000_000

    enum Crop: Equatable {
        case key(String)
        case rect([Float])
    }

    enum Sizing: Equatable {
        case inherited
        case window(Vec2)
        case stage(Vec2)
    }

    struct Shot: Equatable {
        let index: Int
        let story: String
        var output: String
        var variant: String?
        var sizing: Sizing = .inherited
        var dark: Bool?
        var prefer = HeadlessPreferences()
        var textScale: Float?
        var at: Double?
        var crop: Crop?
        var scale: Float?
        var wholeWindow: Bool?
        var settle: Bool?
        var fps: Double?
    }

    struct Defaults {
        var size: Vec2
        var stage: Vec2?
        var scale: Float
        var dark: Bool
        var reduceMotion: Bool
        var reduceTransparency: Bool
        var increaseContrast: Bool
        var textScale: Float
        var at: Double
        var fps: Double
        var wholeWindow: Bool
        var settle: Bool
        var timeScale: Float
        var crop: Crop?
    }

    struct ResolvedShot: Equatable {
        let index: Int
        let story: String
        let output: String
        let variant: String?
        let sizing: Sizing
        let scale: Float
        let dark: Bool
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let increaseContrast: Bool
        let textScale: Float
        let at: Double
        let fps: Double
        let targetFrame: Int
        let crop: Crop?
        let wholeWindow: Bool
        let settle: Bool
    }

    let shots: [Shot]

    init(path: String) throws {
        let data: Data
        do {
            if path == "-" {
                #if os(WASI)
                throw ToolingError.invalidArgument("--plan - requires standard input")
                #else
                data = try FileHandle.standardInput.readToEnd() ?? Data()
                #endif
            } else {
                data = try Data(contentsOf: URL(fileURLWithPath: path))
            }
        } catch {
            throw ToolingError.invalidArgument("\(path == "-" ? "--plan -" : path): \(error.localizedDescription)")
        }
        try self.init(data: data)
    }

    init(data: Data) throws {
        let value: Any
        do {
            guard String(data: data, encoding: .utf8) != nil else { throw ToolingError.invalidArgument("expected UTF-8") }
            value = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        } catch {
            throw ToolingError.invalidArgument("invalid --plan JSON: \(error.localizedDescription)")
        }
        guard let list = value as? [Any] else {
            throw ToolingError.invalidArgument("--plan JSON must be a non-empty array of shot objects")
        }
        guard !list.isEmpty else { throw ToolingError.invalidArgument("--plan JSON must contain at least one shot") }
        var results = [Shot]()
        results.reserveCapacity(list.count)
        for (index, item) in list.enumerated() {
            do { try Self.expand(item, index: index, into: &results) }
            catch { throw ToolingError.invalidArgument("shot #\(index): \(error.localizedDescription)") }
        }
        shots = results
    }

    func resolve(_ base: Defaults) throws -> [ResolvedShot] {
        guard base.at.isFinite, (0...HeadlessRunner.maxScriptSeconds).contains(base.at) else {
            throw ToolingError.invalidArgument("--at must be between 0 and \(Int(HeadlessRunner.maxScriptSeconds)) seconds")
        }
        guard base.fps.isFinite, base.fps > 0, base.fps <= Self.maximumFPS else {
            throw ToolingError.invalidArgument("--fps must be a finite number in (0, \(Int(Self.maximumFPS))]")
        }
        return try shots.map { shot in
            let at = shot.at ?? base.at
            let fps = shot.fps ?? base.fps
            let count = at * fps
            guard count.isFinite, count >= 0, count <= Self.maximumFrames else {
                throw ToolingError.invalidArgument("shot #\(shot.index): at (\(at) s) * fps (\(fps)) exceeds the \(Int(Self.maximumFrames)) frame limit")
            }
            return ResolvedShot(
                index: shot.index, story: shot.story, output: shot.output, variant: shot.variant, sizing: shot.sizing,
                scale: shot.scale ?? base.scale, dark: shot.dark ?? base.dark,
                reduceMotion: shot.prefer.reduceMotion ?? base.reduceMotion,
                reduceTransparency: shot.prefer.reduceTransparency ?? base.reduceTransparency,
                increaseContrast: shot.prefer.increaseContrast ?? base.increaseContrast,
                textScale: shot.textScale ?? base.textScale, at: at, fps: fps, targetFrame: Int(count.rounded()),
                crop: shot.crop ?? base.crop, wholeWindow: shot.wholeWindow ?? base.wholeWindow,
                settle: shot.settle ?? base.settle)
        }
    }

    static func outputPath(_ path: String) -> String {
        #if os(Windows)
        if path.contains("\\") { return path }
        #endif
        return path.contains("/") ? path : "./" + path
    }

    private static let fields: Set<String> = [
        "story", "out", "variant", "size", "stage", "theme", "prefer", "text_scale",
        "at", "crop", "scale", "whole_window", "settle", "fps",
    ]

    private static func expand(_ item: Any, index: Int, into shots: inout [Shot]) throws {
        guard let fields = item as? [String: Any] else { throw ToolingError.invalidArgument("expected a JSON object") }
        if let unknown = fields.keys.filter({ !Self.fields.contains($0) }).sorted().first {
            throw ToolingError.invalidArgument("unknown field \(String(reflecting: unknown))")
        }
        let object = fields.filter { !($0.value is NSNull) }
        guard let story = object["story"] as? String, !story.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolingError.invalidArgument("\"story\" must be a non-empty string")
        }
        var shot = Shot(index: index, story: story, output: "")
        if let value = object["variant"] {
            if let name = value as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                shot.variant = name
            } else if !HeadlessRunner.isJSONBool(value), let n = value as? NSNumber,
                      let integer = UInt64(n.stringValue), integer >= 1 {
                shot.variant = String(integer)
            } else {
                throw ToolingError.invalidArgument("\"variant\" must be a non-empty string or positive integer (>= 1)")
            }
        }
        if let size = object["size"] {
            guard object["stage"] == nil else { throw ToolingError.invalidArgument("\"stage\" conflicts with \"size\"") }
            shot.sizing = .window(try dimensions(size, "size"))
        } else if let stage = object["stage"] {
            shot.sizing = .stage(try dimensions(stage, "stage"))
        }
        if let theme = object["theme"] {
            guard let name = theme as? String, name == "dark" || name == "light" else {
                throw ToolingError.invalidArgument("\"theme\" must be \"dark\" or \"light\"")
            }
            shot.dark = name == "dark"
        }
        if let value = object["prefer"] { shot.prefer = try preferences(value) }
        if let value = object["text_scale"] { shot.textScale = try HeadlessPreferences.scale(number(value).map(Float.init)) }
        if let value = object["crop"] { shot.crop = try crop(value) }
        if let value = object["scale"] { shot.scale = try positive(value, "scale") }
        if let value = object["whole_window"] { shot.wholeWindow = try bool(value, "whole_window") }
        if let value = object["settle"] { shot.settle = try bool(value, "settle") }
        if let value = object["fps"] {
            guard let fps = number(value), fps > 0, fps <= maximumFPS else {
                throw ToolingError.invalidArgument("\"fps\" must be a finite number in (0, \(Int(maximumFPS))]")
            }
            shot.fps = fps
        }

        guard let output = object["out"] else { throw ToolingError.invalidArgument("missing required field \"out\"") }
        if let times = object["at"] as? [Any] {
            guard let paths = output as? [Any] else {
                throw ToolingError.invalidArgument("when \"at\" is an array, \"out\" must be an array of the same length")
            }
            guard !times.isEmpty else { throw ToolingError.invalidArgument("\"at\" array must not be empty") }
            guard times.count == paths.count else {
                throw ToolingError.invalidArgument("\"at\" array length (\(times.count)) must match \"out\" array length (\(paths.count))")
            }
            var pairs = [(Double, String)]()
            pairs.reserveCapacity(times.count)
            for i in times.indices {
                let seconds: Double
                do { seconds = try time(times[i]) }
                catch { throw ToolingError.invalidArgument("\(error.localizedDescription) (at[\(i)])") }
                do { pairs.append((seconds, try path(paths[i]))) }
                catch { throw ToolingError.invalidArgument("\(error.localizedDescription) (out[\(i)])") }
            }
            pairs.sort { !$1.0.isTotallyOrdered(belowOrEqualTo: $0.0) }
            for (seconds, path) in pairs {
                shot.at = seconds
                shot.output = path
                shots.append(shot)
            }
        } else {
            guard !(output is [Any]) else {
                throw ToolingError.invalidArgument("\"out\" array requires a matching \"at\" array of the same length")
            }
            if let value = object["at"] { shot.at = try time(value) }
            shot.output = try path(output)
            shots.append(shot)
        }
    }

    private static func path(_ value: Any) throws -> String {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.utf8.contains(0) else {
            throw ToolingError.invalidArgument("\"out\" must be a non-empty path string without NUL bytes")
        }
        return text
    }

    private static func time(_ value: Any) throws -> Double {
        guard let seconds = number(value), (0...HeadlessRunner.maxScriptSeconds).contains(seconds) else {
            throw ToolingError.invalidArgument("\"at\" must be a finite number between 0 and \(Int(HeadlessRunner.maxScriptSeconds))")
        }
        return seconds
    }

    private static func number(_ value: Any) -> Double? {
        guard !HeadlessRunner.isJSONBool(value), let n = (value as? NSNumber)?.doubleValue, n.isFinite else { return nil }
        return n
    }

    private static func bool(_ value: Any, _ field: String) throws -> Bool {
        guard HeadlessRunner.isJSONBool(value), let flag = value as? Bool else {
            throw ToolingError.invalidArgument("\"\(field)\" must be a boolean")
        }
        return flag
    }

    private static func positive(_ value: Any, _ field: String) throws -> Float {
        guard let n = number(value), Float(n).isFinite, Float(n) > 0 else {
            throw ToolingError.invalidArgument("\"\(field)\" must be a finite number above 0")
        }
        return Float(n)
    }

    private static func dimensions(_ value: Any, _ field: String) throws -> Vec2 {
        if let text = value as? String { return try ToolingArgs.dimensions(text, flag: "--" + field) }
        if let pair = value as? [Any], pair.count == 2 {
            return try Vec2(positive(pair[0], field), positive(pair[1], field))
        }
        throw ToolingError.invalidArgument("\"\(field)\" must be \"WxH\" or [width, height], both finite numbers above 0")
    }

    private static func preferences(_ value: Any) throws -> HeadlessPreferences {
        if let text = value as? String { return try .parse(text) }
        if let list = value as? [Any] {
            var merged = HeadlessLivePreferences()
            for item in list {
                guard let text = item as? String, !text.contains(",") else {
                    throw ToolingError.invalidArgument("\"prefer\" array entries must be \"reduce-motion\", \"reduce-transparency\", or \"increase-contrast\"")
                }
                merged.merge(.init(prefer: try HeadlessPreferences.parse(text)))
            }
            return merged.prefer
        }
        if value is [String: Any] { return try .parse(value) }
        throw ToolingError.invalidArgument("\"prefer\" must be a comma-separated string, array of names, or boolean object")
    }

    private static func crop(_ value: Any) throws -> Crop {
        let rect: [Float]
        if let text = value as? String {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolingError.invalidArgument("\"crop\" must not be empty")
            }
            if !text.contains(",") { return .key(text) }
            rect = try text.split(separator: ",", omittingEmptySubsequences: false).map { item in
                guard let n = Double(item.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    throw ToolingError.invalidArgument("\"crop\" must be a key/path or x,y,w,h in points")
                }
                return Float(n)
            }
        } else if let list = value as? [Any], list.count == 4 {
            rect = try list.map { item in
                guard let n = number(item) else { throw ToolingError.invalidArgument("\"crop\" array must contain 4 numbers") }
                return Float(n)
            }
        } else {
            throw ToolingError.invalidArgument("\"crop\" must be a non-empty key/path string, \"x,y,w,h\", or [x, y, w, h]")
        }
        guard rect.count == 4 else { throw ToolingError.invalidArgument("\"crop\" rectangle must have 4 values (x,y,w,h)") }
        guard rect.allSatisfy(\.isFinite), rect[0] >= 0, rect[1] >= 0, rect[2] > 0, rect[3] > 0 else {
            throw ToolingError.invalidArgument("\"crop\" rectangle needs x >= 0, y >= 0, w > 0, h > 0")
        }
        return .rect(rect)
    }
}

extension ToolingArgs {
    func validatePlaygroundCaptures() throws {
        if let planPath {
            if planPath.isEmpty {
                throw ToolingError.invalidArgument("--plan needs a non-empty file path or - for stdin")
            }
            if hasPlayground || playgroundVariant != nil {
                throw ToolingError.invalidArgument("--plan specifies story and variant per shot; drop --playground and --variant")
            }
            if snapPath != nil || videoPath != nil || outDir != nil || framesDir != nil || stripPath != nil
                || treePath != nil || tracePath != nil || htmlPath != nil || desktopPath != nil
                || scriptArg != nil || clipOut != nil || listScenes || listStories || listWindows || firstPixels
                || frameCount != nil || durationOverride != nil || durationAuto || untilIdle != nil || maxDuration != nil
                || atMark != nil || startMark != nil || atMarkExpr != nil || startMarkExpr != nil
                || isNative || realtime || inspectSocket != nil || hotSnapshotOutPath != nil || shutter != nil
                || snapOnPatch != nil || hotControl != nil
                || videoCodec != nil || prores != nil || crf != nil || bitrate != nil {
                throw ToolingError.invalidArgument("--plan cannot be combined with single-run capture, script, or listing flags")
            }
            if let atTime, !atTime.isFinite || atTime < 0 {
                throw ToolingError.invalidArgument("--at must be finite and non-negative")
            }
        }
        if playgroundVariant != nil && !hasPlayground {
            throw ToolingError.invalidArgument("--variant needs --playground")
        }
        if let stageSize {
            guard hasPlayground || planPath != nil else {
                throw ToolingError.invalidArgument("--stage needs --playground")
            }
            guard viewportOverride == nil else { throw ToolingError.invalidArgument("--stage conflicts with --size") }
            guard stageSize.x.isFinite, stageSize.y.isFinite, stageSize.x > 0, stageSize.y > 0 else {
                throw ToolingError.invalidArgument("--stage must be finite and above zero")
            }
        }
        let pixels = snapPath != nil || videoPath != nil || outDir != nil || framesDir != nil || stripPath != nil || planPath != nil
        let range = frameCount != nil || durationOverride != nil || durationAuto || untilIdle != nil || maxDuration != nil
        if cropKey != nil && !pixels && !range { throw ToolingError.invalidArgument("--crop KEY needs --snap") }
        if wholeWindow && !pixels && !range {
            throw ToolingError.invalidArgument("--whole-window needs --snap, --video, --out, --strip or a frame range")
        }
        if stageOnly && (!hasPlayground || !(pixels || range)) {
            throw ToolingError.invalidArgument("--stage-only needs --playground and pixel output")
        }
        if stageOnly && wholeWindow { throw ToolingError.invalidArgument("--stage-only conflicts with --whole-window") }
        if desktopPath != nil && (cropKey != nil || stageOnly || listStories) {
            throw ToolingError.invalidArgument("Keyed crop, stage capture and story listing require a single-window capture")
        }
    }

    static func dimensions(_ raw: String, flag: String) throws -> Vec2 {
        let parts = raw.lowercased().split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let w = Float(parts[0].trimmingCharacters(in: .whitespaces)), w.isFinite, w > 0,
              let h = Float(parts[1].trimmingCharacters(in: .whitespaces)), h.isFinite, h > 0 else {
            throw ToolingError.invalidArgument("\(flag) is WxH, both above 0: \(raw)")
        }
        return Vec2(w, h)
    }
}
