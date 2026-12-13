import Foundation
import Testing
@testable import Rune

@Suite("Headless video encoding")
struct HeadlessVideoConfigTests {
    private func value(_ name: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    @Test func videoFlagParsersEnforceNumericSyntaxAndPreserveExtraArguments() throws {
        let args = try ToolingArgs.parseChecked(["--video", "take.mov", "--codec", "HEVC", "--crf", "14", "--custom", "x"])
        #expect(args.videoCodec == .hevc && args.crf == 14)
        #expect(args.extraArgs == ["--custom", "x"])
        #expect(try VideoCodec.parse("h265") == .hevc)
        #expect(try VideoCodec.parse("h264") == .h264)
        #expect(try ProResProfile.parse("4444-XQ") == .proRes4444XQ)
        #expect(try ProResProfile.parse("422hq") == .hq422)
        #expect(try ProResProfile.parse("4444") == .proRes4444)
        for n: UInt8 in [0, 14, 63] {
            #expect(try ToolingArgs.parseCRF(String(n)) == n)
        }
        for bad in ["", "-1", "+1", "64", "18.5", "18;rm", "abc"] {
            #expect(throws: ToolingError.self) { try ToolingArgs.parseCRF(bad) }
        }
        for (input, expected) in [("20M", "20M"), ("20m", "20M"), ("8000K", "8000k"),
                                  ("12.5m", "12.5M"), ("1g", "1G"), ("5000000", "5000000")] {
            #expect(try ToolingArgs.parseBitrate(input) == expected)
        }
        for bad in ["", "0", "0M", "-20M", "+20M", ".5M", "10.", "1..2M", "10MB", "10 M",
                    "10M;id", "10M -vf scale=1:1", "-i", "NaN", "inf", "10M\n-y", "2e3M",
                    String(repeating: "9", count: 33), "1Ｍ"] {
            #expect(throws: ToolingError.self) { try ToolingArgs.parseBitrate(bad) }
        }
        for invalid in [
            ["--codec", "hevc"], ["--prores", "4444"], ["--bitrate", "20M"], ["--crf", "18"],
            ["--video", "out.mp4", "--crf", "14", "--bitrate", "20M"],
            ["--video", "out.mov", "--codec", "hevc", "--prores", "4444"],
            ["--video", "out.mp4", "--codec", "vp9"], ["--video", "out.mp4", "--codec", "libx265 -f null"],
            ["--video", "out.mov", "--prores", "proxy"], ["--video", "out.mp4", "--crf", "64"],
            ["--video", "out.mp4", "--bitrate", "10M;rm"], ["--video", "out.mp4", "--bitrate"],
        ] {
            #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked(invalid) }
        }
    }

    @Test func containerLimits() throws {
        let invalid: [(VideoContainer, VideoConfig)] = [
            (.mp4, VideoConfig(prores: .proRes4444)), (.webm, VideoConfig(codec: .hevc)),
            (.mov, VideoConfig(crf: 18)), (.mov, VideoConfig(bitrate: "20M")),
            (.mp4, VideoConfig(crf: 52)), (.mp4, VideoConfig(crf: 18, bitrate: "10M")),
            (.mp4, VideoConfig(bitrate: "10M -i evil")), (.webm, VideoConfig(crf: 64)),
        ]
        for (container, config) in invalid {
            #expect(throws: ToolingError.self) { try config.validate(for: container) }
        }
        try VideoConfig(codec: .hevc, crf: 14).validate(for: .mov)
        try VideoConfig(crf: 63).validate(for: .webm)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        let args = try ToolingArgs.parseChecked(["--video", path.path, "--crf", "18"])
        let app = App<Bool>("invalid output", size: Vec2(10, 10), init: {
            Issue.record("invalid container should fail before initialization")
            return false
        }) { _, _ in el() }
        #expect(throws: ToolingError.self) { try HeadlessRunner.run(app, args: args) }
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

    @Test func defaultSDRCommandAndLocalOutputPath() throws {
        let args = try VideoConfig(seekable: true).ffmpegArguments(output: "out.mp4", width: 22, height: 14, fps: 60)
        #expect(args == [
            "-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-f", "rawvideo", "-pix_fmt", "rgba",
            "-s", "22x14", "-r", "60", "-i", "-", "-c:v", "libx264", "-preset", "slow", "-crf", "22",
            "-g", "1", "-keyint_min", "1", "-sc_threshold", "0", "-map_metadata", "-1",
            "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709",
            "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
            "-movflags", "+faststart", "out.mp4",
        ])
        for path in ["-file.mp4", "file:local.mov", "https://example.invalid/out.webm"] {
            let argv = try VideoConfig().ffmpegArguments(output: path, width: 9, height: 9, fps: 24)
            #expect(argv.last == "./" + path)
        }
    }

    @Test func frameAndStreamColorTagsAgreeAcrossContainers() throws {
        let cases: [(SurfaceColorInfo, String, String, String, String)] = [
            (.srgb, "bt709", "bt709", "bt709", "bt709"),
            (.bt601, "bt601", "smpte170m", "bt709", "bt709"),
            (.init(gamut: .displayP3), "bt709", "bt709", "smpte432", "bt709"),
            (.init(matrix: .bt2020, transfer: .pq, gamut: .bt2020), "bt2020", "bt2020nc", "bt2020", "smpte2084"),
            (.init(matrix: .bt2020, transfer: .hlg, gamut: .bt2020), "bt2020", "bt2020nc", "bt2020", "arib-std-b67"),
        ]
        for (color, matrix, space, primaries, transfer) in cases {
            for highDepth in [false, true] {
                let outputs: [(String, VideoCodec?)] = [
                    ("clip.mp4", .h264), ("clip.mp4", .hevc), ("clip.mov", nil), ("clip.webm", nil)
                ]
                for (output, codec) in outputs {
                    let config = VideoConfig(codec: codec, highDepth: highDepth, color: color)
                    let args = try config.ffmpegArguments(output: output, width: 128, height: 64, fps: 30)
                    let scale = "scale=out_color_matrix=\(matrix):out_range=tv"
                    let format = codec != .h264 && config.pipesHighDepth ? "yuv420p10le" : "yuv420p"
                    let filter = output.hasSuffix(".mov") ? scale :
                        "pad=ceil(iw/2)*2:ceil(ih/2)*2,\(scale),format=\(format)"
                    let tags = "setparams=range=tv:color_primaries=\(primaries):color_trc=\(transfer):colorspace=\(space)"
                    #expect(value("-vf", in: args) == "\(filter),\(tags)")
                    #expect(value("-color_primaries", in: args) == primaries)
                    #expect(value("-color_trc", in: args) == transfer)
                    #expect(value("-colorspace", in: args) == space)
                }
            }
        }
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @Test func encodedStreamsPreserveColorTags() throws {
        guard let ffmpeg = ToolingVideoEncoder.findFFmpegOnPath(),
              let ffprobe = RuneExecutableSearch.find("ffprobe") else { return }
        func output(_ executable: String, _ arguments: [String]) throws -> String? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardError = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
        guard let encoders = try output(ffmpeg, ["-hide_banner", "-loglevel", "error", "-encoders"]),
              try output(ffprobe, ["-version"]) != nil else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func check(_ file: String, color: SurfaceColorInfo, space: String, transfer: String, primaries: String) throws {
            let config = VideoConfig(color: color)
            let path = folder.appendingPathComponent(file).path
            let encoder = try ToolingVideoEncoder(outputPath: path, width: 64, height: 64, fps: 30, config: config)
            let frame = [UInt8](repeating: 0, count: 64 * 64 * (config.pipesHighDepth ? 8 : 4))
            try encoder.writeFrameBytes(frame)
            try encoder.writeFrameBytes(frame)
            _ = try encoder.finish()
            let args = ["-v", "error", "-select_streams", "v:0", "-show_entries",
                        "stream=color_range,color_space,color_transfer,color_primaries",
                        "-of", "default=noprint_wrappers=1", path]
            let tags = try #require(try output(ffprobe, args))
            let lines = Set(tags.split(whereSeparator: \.isNewline).map(String.init))
            #expect(lines.contains("color_space=" + space), "\(file): \(tags)")
            #expect(lines.contains("color_transfer=" + transfer), "\(file): \(tags)")
            #expect(lines.contains("color_primaries=" + primaries), "\(file): \(tags)")
            if !file.hasSuffix(".mov") { #expect(lines.contains("color_range=tv")) }
        }
        for (name, file) in [("libx264", "sdr.mp4"), ("prores_ks", "sdr.mov"), ("libvpx-vp9", "sdr.webm")] {
            if encoders.contains(" \(name) ") {
                try check(file, color: .srgb, space: "bt709", transfer: "bt709", primaries: "bt709")
            }
        }
        if encoders.contains(" libx265 "),
           try output(ffmpeg, ["-hide_banner", "-h", "encoder=libx265"])?.contains("yuv420p10le") == true {
            try check("pq.mp4", color: .init(matrix: .bt2020, transfer: .pq, gamut: .bt2020),
                      space: "bt2020nc", transfer: "smpte2084", primaries: "bt2020")
            try check("hlg.mp4", color: .init(matrix: .bt2020, transfer: .hlg, gamut: .bt2020),
                      space: "bt2020nc", transfer: "arib-std-b67", primaries: "bt2020")
        }
    }
    #endif

    @Test func highDepthAndHDRTags() throws {
        func command(_ path: String, _ config: VideoConfig) throws -> [String] {
            try config.ffmpegArguments(output: path, width: 3840, height: 2160, fps: 24)
        }
        let mov = try command("master.mov", VideoConfig(highDepth: true))
        #expect(value("-pix_fmt", in: mov) == "rgba64le")
        #expect(value("-c:v", in: mov) == "prores_ks")
        #expect(value("-profile:v", in: mov) == "5")
        #expect(value("-vendor", in: mov) == "apl0")
        let hq = try command("out.mov", VideoConfig(prores: .hq422))
        #expect(value("-profile:v", in: hq) == "hq" && hq.contains("yuv422p10le"))
        let profile = try command("out.mov", VideoConfig(prores: .proRes4444, highDepth: true))
        #expect(value("-profile:v", in: profile) == "4444" && profile.contains("yuva444p10le"))
        let pq = SurfaceColorInfo(matrix: .bt2020, transfer: .pq, gamut: .bt2020)
        let hevc = try command("out.mp4", VideoConfig(seekable: true, crf: 14, color: pq))
        let tags = [
            "-pix_fmt": "rgba64le", "-c:v": "libx265", "-profile:v": "main10", "-tag:v": "hvc1",
            "-crf": "14", "-color_primaries": "bt2020", "-color_trc": "smpte2084", "-colorspace": "bt2020nc",
            "-color_range": "tv", "-g": "1", "-keyint_min": "1", "-preset": "slow", "-map_metadata": "-1",
        ]
        for (name, expected) in tags { #expect(value(name, in: hevc) == expected) }
        #expect(value("-vf", in: hevc)?.contains("format=yuv420p10le") == true)
        #expect(!hevc.contains("-sc_threshold"))
        let hlg = SurfaceColorInfo(matrix: .bt2020, transfer: .hlg, gamut: .bt2020)
        let vp9 = try command("out.webm", VideoConfig(bitrate: "8000K", color: hlg))
        #expect(value("-color_trc", in: vp9) == "arib-std-b67")
        #expect(value("-profile:v", in: vp9) == "2")
        #expect(value("-b:v", in: vp9) == "8000k")
        #expect(!vp9.contains("-crf"))
        let x264 = try command("out.mov", VideoConfig(codec: .h264, bitrate: "20m", highDepth: true))
        #expect(value("-c:v", in: x264) == "libx264")
        #expect(value("-b:v", in: x264) == "20M")
        #expect(value("-vf", in: x264)?.contains("format=yuv420p,setparams=") == true)
        #expect(!x264.contains("-crf"))
    }
}
