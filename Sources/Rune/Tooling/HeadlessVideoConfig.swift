import Foundation

/// Compression formats available for H.264/HEVC outputs. WebM uses VP9.
public enum VideoCodec: String, Sendable, Equatable {
    case h264
    case hevc

    public static func parse(_ value: String) throws -> Self {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "h264": return .h264
        case "h265", "hevc": return .hevc
        default: throw ToolingError.invalidArgument("--codec is h264 or hevc: \(value)")
        }
    }
}

public enum ProResProfile: String, Sendable, Equatable {
    case hq422 = "422hq"
    case proRes4444 = "4444"
    case proRes4444XQ = "4444xq"

    public static func parse(_ value: String) throws -> Self {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "422hq", "422-hq": return .hq422
        case "4444": return .proRes4444
        case "4444xq", "4444-xq": return .proRes4444XQ
        default: throw ToolingError.invalidArgument("--prores is 4444, 4444xq or 422hq: \(value)")
        }
    }
}

enum VideoContainer: String, Sendable {
    case mp4, mov, webm

    init(path: String) throws {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard let container = Self(rawValue: ext) else { throw ToolingError.unsupportedVideoContainer(ext: ext) }
        self = container
    }
}

extension ToolingArgs {
    static func parseCRF(_ value: String) throws -> UInt8 {
        let number = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard number.utf8.allSatisfy({ (48...57).contains($0) }), let n = UInt8(number), n <= 63 else {
            throw ToolingError.invalidArgument("--crf must be an integer in 0..=63: \(value)")
        }
        return n
    }

    static func parseBitrate(_ value: String) throws -> String {
        let invalid = ToolingError.invalidArgument("--bitrate must be a positive rate such as 20M or 8000k: \(value)")
        var rate = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...32).contains(rate.utf8.count), rate.utf8.allSatisfy({ $0 < 128 }) else { throw invalid }
        let unit: String
        switch rate.last {
        case "k", "K": unit = "k"
        case "m", "M": unit = "M"
        case "g", "G": unit = "G"
        default: unit = ""
        }
        if !unit.isEmpty { rate.removeLast() }
        guard !rate.hasPrefix("."), !rate.hasSuffix("."),
              rate.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
              let n = Double(rate), n.isFinite, n > 0 else { throw invalid }
        return rate + unit
    }

    func validateVideoOutput() throws {
        if let path = videoPath { try VideoConfig(args: self).validate(for: VideoContainer(path: path)) }
    }
}

struct VideoConfig: Sendable, Equatable {
    var seekable = false
    var codec: VideoCodec?
    var prores: ProResProfile?
    var crf: UInt8?
    var bitrate: String?
    var highDepth = false
    var color = SurfaceColorInfo.srgb

    var isHDR: Bool { color.transfer.isHDR }
    var pipesHighDepth: Bool { highDepth || isHDR }

    func validate(for container: VideoContainer) throws {
        if crf != nil, bitrate != nil { throw ToolingError.invalidArgument("--crf cannot be combined with --bitrate") }
        if codec != nil, prores != nil { throw ToolingError.invalidArgument("--codec cannot be combined with --prores") }
        if let bitrate { _ = try ToolingArgs.parseBitrate(bitrate) }
        if container != .mov, prores != nil {
            throw ToolingError.invalidArgument("--prores requires a .mov output file")
        }
        switch container {
        case .mov where codec == nil:
            if crf != nil || bitrate != nil {
                let flag = crf == nil ? "--bitrate" : "--crf"
                throw ToolingError.invalidArgument("\(flag) is not supported for ProRes .mov. Use --prores 422hq|4444|4444xq or --codec h264|hevc")
            }
        case .mov, .mp4:
            if let crf, crf > 51 {
                let label = container == .mp4 ? ".mp4" : "H.264/HEVC"
                throw ToolingError.invalidArgument("--crf for \(label) must be in 0..=51 (got \(crf))")
            }
        case .webm:
            if codec != nil { throw ToolingError.invalidArgument("--codec h264|hevc is not supported for .webm (VP9 only)") }
            if let crf, crf > 63 {
                throw ToolingError.invalidArgument("--crf for .webm must be in 0..=63 (got \(crf))")
            }
        }
    }

    private var matrices: (scale: String, space: String) {
        switch color.matrix {
        case .bt601: ("bt601", "smpte170m")
        case .bt709: ("bt709", "bt709")
        case .bt2020: ("bt2020", "bt2020nc")
        }
    }

    private var primaries: String {
        switch color.gamut {
        case .bt2020: "bt2020"
        case .displayP3: "smpte432"
        case .srgb: "bt709"
        }
    }

    private var transfer: String {
        switch color.transfer {
        case .pq: "smpte2084"
        case .hlg: "arib-std-b67"
        case .srgb, .linear, .bt709: "bt709"
        }
    }

    private var colorTags: [String] {
        if isHDR {
            return ["-color_primaries", primaries, "-color_trc", transfer,
                    "-colorspace", matrices.space, "-color_range", "tv"]
        }
        return ["-colorspace", matrices.space, "-color_primaries", primaries, "-color_trc", transfer]
    }

    func ffmpegArguments(output: String, width: Int, height: Int, fps: Double) throws -> [String] {
        let container = try VideoContainer(path: output)
        try validate(for: container)
        let bitrate = try bitrate.map(ToolingArgs.parseBitrate)
        let scale = "scale=out_color_matrix=\(matrices.scale):out_range=tv"
        // FFmpeg 9+ prefers filtered frame tags over stream metadata. Stamp
        // each converted YUV frame as well as the output stream.
        let tags = "setparams=range=tv:color_primaries=\(primaries):color_trc=\(transfer):colorspace=\(matrices.space)"
        func even(_ high: Bool) -> String {
            let format = high ? "yuv420p10le" : "yuv420p"
            return "pad=ceil(iw/2)*2:ceil(ih/2)*2,\(scale),format=\(format),\(tags)"
        }
        let rate = Int(exactly: fps).map(String.init) ?? String(fps)
        var args = [
            "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
            "-f", "rawvideo", "-pix_fmt", pipesHighDepth ? "rgba64le" : "rgba",
            "-s", "\(width)x\(height)", "-r", rate, "-i", "-",
        ]
        switch container {
        case .mov where codec == nil:
            args += ["-c:v", "prores_ks"]
            switch prores ?? (pipesHighDepth ? .proRes4444XQ : .proRes4444) {
            case .hq422: args += ["-profile:v", "hq", "-pix_fmt", "yuv422p10le"]
            case .proRes4444: args += ["-profile:v", "4444", "-pix_fmt", "yuva444p10le"]
            case .proRes4444XQ: args += ["-profile:v", "5"]
            }
            args += ["-vf", "\(scale),\(tags)", "-vendor", "apl0"] + colorTags
        case .mp4, .mov:
            let hevc = (codec ?? (isHDR ? .hevc : .h264)) == .hevc
            args += ["-c:v", hevc ? "libx265" : "libx264", "-preset", seekable ? "slow" : "medium"]
            if hevc && pipesHighDepth { args += ["-profile:v", "main10"] }
            if let bitrate { args += ["-b:v", bitrate] }
            else { args += ["-crf", String(crf ?? (seekable ? 22 : 18))] }
            if seekable {
                args += ["-g", "1", "-keyint_min", "1"]
                if !hevc { args += ["-sc_threshold", "0"] }
                args += ["-map_metadata", "-1"]
            }
            args += ["-vf", even(hevc && pipesHighDepth)]
            if hevc { args += ["-tag:v", "hvc1"] }
            args += colorTags + ["-movflags", "+faststart"]
        case .webm:
            args += ["-c:v", "libvpx-vp9"]
            if pipesHighDepth { args += ["-profile:v", "2"] }
            if let bitrate { args += ["-b:v", bitrate] }
            else { args += ["-crf", String(crf ?? 30), "-b:v", "0"] }
            args += ["-row-mt", "1", "-deadline", "good", "-cpu-used", "4", "-vf", even(pipesHighDepth)]
            args += colorTags
            if seekable { args += ["-g", "1"] }
        }
        #if !os(WASI)
        args.append(InspectionOutput.localArgument(output))
        #else
        let prefix = output.prefix { $0 != "/" && $0 != "\\" }
        args.append(output.hasPrefix("-") || prefix.contains(":") ? "./" + output : output)
        #endif
        return args
    }
}

extension VideoConfig {
    init(args: ToolingArgs, highDepth: Bool = false, color: SurfaceColorInfo = .srgb) {
        self.init(seekable: args.seekable, codec: args.videoCodec, prores: args.prores, crf: args.crf,
                  bitrate: args.bitrate, highDepth: highDepth, color: color)
    }
}
