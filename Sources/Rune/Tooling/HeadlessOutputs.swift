import Foundation
import RuneRef

/// Stream a selected clip to all of its outputs. A video or strip retains the
/// initial target dimensions even if a later script action resizes the window.
final class HeadlessOutputs {
    let args: ToolingArgs
    let dumpDir: String?
    private(set) var trace: ToolingTraceWriter?
    var frameWriter: HeadlessFrameWriter?
    private var video: HeadlessMovieWriter?
    private var pngs: HeadlessWriteQueue?
    private var wideVideo = false
    private var strip: [Frame] = []

    init(args: ToolingArgs, viewport: Vec2?, sink: (any FrameSink)?) throws {
        self.args = args
        dumpDir = args.outDir ?? args.framesDir
        frameWriter = sink.map(HeadlessFrameWriter.init)
        if let viewport { try bindTrace(viewport) }
    }

    /// The --window target may be opened by a script after playback starts.
    func bindTrace(_ viewport: Vec2) throws {
        guard trace == nil else { return }
        trace = args.tracePath.map {
            ToolingTraceWriter(path: $0, viewport: viewport, fps: args.fps, scale: args.pixelScale, traceAll: args.traceAll)
        }
        try trace?.enableBackgroundWriter()
    }

    var requested: Bool { dumpDir != nil || args.stripPath != nil || args.videoPath != nil || frameWriter != nil }

    func deliver(_ pixels: Frame, clip: inout HeadlessClip, index: Int, time: Double, sample: Bool,
                 capture: GpuFrameOutput? = nil, lights: [[Float]]? = nil) throws {
        let fixed = args.videoPath != nil || (args.stripPath != nil && sample)
        let frame = clip.outputFrame(pixels, fixed: fixed)
        let color = capture?.color ?? .srgb
        let wide = capture?.wide.map { raw in
            var bytes = raw
            if let lights {
                HeadlessRunner.paintTrafficLights(&bytes, width: pixels.width, height: pixels.height, wide: true,
                                                 scale: args.pixelScale, lights: lights)
            }
            return clip.crop?.padded(bytes, sourceWidth: pixels.width, sourceHeight: pixels.height, bytesPerPixel: 8) ?? bytes
        }
        if let path = args.videoPath {
            if video == nil {
                let config = VideoConfig(args: args, highDepth: wide != nil, color: color)
                wideVideo = config.pipesHighDepth
                let encoder = try ToolingVideoEncoder(outputPath: path, width: clip.fixedSize?.width ?? frame.width,
                                                       height: clip.fixedSize?.height ?? frame.height,
                                                       fps: args.videoRate, config: config)
                video = HeadlessMovieWriter(encoder)
            }
            let bytes: [UInt8]
            if wideVideo {
                bytes = wide ?? CapturePixels.decodeRGBA64LE(frame.rgba, format: .rgba8Unorm, premultiplied: false,
                                                             srgbBlend: true, encode: .native)
            } else {
                bytes = wide.map(CapturePixels.rgba16To8) ?? frame.rgba
            }
            let fit = clip.fixedSize?.padded(bytes, sourceWidth: frame.width, sourceHeight: frame.height,
                                             bytesPerPixel: wideVideo ? 8 : 4)
            try video?.writeFrameBytes(fit ?? bytes)
        }
        try frameWriter?.write(frame, scale: args.pixelScale, index: index, timeS: time)
        if sample, let dumpDir {
            let url = URL(fileURLWithPath: dumpDir).appendingPathComponent(String(format: "frame_%04d.png", index))
            let workers = pngs ?? HeadlessWriteQueue(name: "rune-png", capacity: HeadlessWriteQueue.depth * 2,
                                                     workers: min(4, max(1, ProcessInfo.processInfo.activeProcessorCount)))
            pngs = workers
            try workers.submit {
                if let wide {
                    try CapturePixels.writePNG16LE(to: url, width: frame.width, height: frame.height, bytes: wide,
                                                   color: color)
                } else {
                    try frame.writePNG(to: url)
                }
            }
        }
        if sample, args.stripPath != nil {
            let tile = clip.fixedSize?.crop(frame) ?? frame
            _ = try HeadlessRunner.cropsPx(args.cropRects, scale: args.pixelScale,
                                           frameWidth: tile.width, frameHeight: tile.height)
            strip.append(try HeadlessRunner.tileCrops(tile, cropRectsPt: args.cropRects, scale: args.pixelScale))
        }
    }

    func finish() throws {
        if let path = args.stripPath, !strip.isEmpty {
            guard let gap = Int(exactly: (4 * args.pixelScale).rounded(.towardZero)),
                  let image = HeadlessRunner.tiledStrip(frames: strip, cols: args.stripCols, gap: gap) else {
                throw ToolingError.invalidArgument("\(path): the strip is too large to build")
            }
            try image.writePNG(to: URL(fileURLWithPath: path))
        }
        try pngs?.finish()
        try trace?.finish()
        try video?.finish()
        try frameWriter?.finish()
    }
}
