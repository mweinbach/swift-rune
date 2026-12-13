import RuneRef

/// A crop is resolved against the first output frame's layout. Even dimensions
/// allow 4:2:0 output without changing the origin as the viewport resizes.
struct CapturePixelRect: Equatable, Sendable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    var coordinates: [Int] { [x, y, width, height] }
    var even: Self { Self(x: x, y: y, width: width + width % 2, height: height + height % 2) }

    /// Round outward in the scene's f32 coordinate space and intersect with the readback.
    static func clipped(_ rect: [Float], scale: Float, width: Int, height: Int) -> Self? {
        guard rect.count == 4, scale.isFinite, scale > 0, width > 0, height > 0 else { return nil }
        func bound(_ pt: Float, to edge: Int, _ rule: FloatingPointRoundingRule) -> Int {
            let px = (pt * scale).rounded(rule)
            if !(px > 0) { return 0 }
            if px >= Float(edge) { return edge }
            return Int(px)
        }
        let x0 = bound(rect[0], to: width, .down)
        let y0 = bound(rect[1], to: height, .down)
        let x1 = bound(rect[0] + rect[2], to: width, .up)
        let y1 = bound(rect[1] + rect[3], to: height, .up)
        guard x0 < x1, y0 < y1 else { return nil }
        return Self(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The locked rectangle can extend beyond the new frame. Preserve the
    /// exact requested extent and clear uncovered RGBA8 or RGBA16LE pixels.
    func padded(_ pixels: [UInt8], sourceWidth: Int, sourceHeight: Int, bytesPerPixel: Int = 4) -> [UInt8] {
        guard x >= 0, y >= 0, width >= 0, height >= 0, sourceWidth >= 0, sourceHeight >= 0, bytesPerPixel > 0,
              sourceWidth <= Int.max / bytesPerPixel / max(1, sourceHeight),
              width <= Int.max / bytesPerPixel / max(1, height),
              pixels.count == sourceWidth * sourceHeight * bytesPerPixel else { return [] }
        if x == 0 && y == 0 && sourceWidth == width && sourceHeight == height { return pixels }
        let stride = width * bytesPerPixel
        var result = [UInt8](repeating: 0, count: stride * height)
        let rows = min(height, sourceHeight - y)
        guard x < sourceWidth, rows > 0 else { return result }
        let rowBytes = min(width, sourceWidth - x) * bytesPerPixel
        for row in 0..<rows {
            let src = ((y + row) * sourceWidth + x) * bytesPerPixel
            let dst = row * stride
            result.replaceSubrange(dst..<(dst + rowBytes), with: pixels[src..<(src + rowBytes)])
        }
        return result
    }

    func crop(_ frame: Frame) -> Frame {
        Frame(width: width, height: height,
              rgba: padded(frame.rgba, sourceWidth: frame.width, sourceHeight: frame.height))
    }
}

extension ToolingArgs {
    var captureCropRequested: Bool { cropKey != nil || stageOnly }
}

extension HeadlessRunner {
    /// Resolve keys while the captured frame's layout is current (tooling/crop.rs).
    static func snapshotRect<State>(
        runtime: Runtime<State>, args: ToolingArgs, width: Int, height: Int
    ) throws -> CapturePixelRect? {
        let searchStage = args.hasPlayground && !args.wholeWindow
        let key = args.cropKey
        guard key != nil || searchStage else { return nil }

        let all = runtime.elements()
        let stage = searchStage
            ? all.first { !$0.exiting && Runtime<State>.isPlaygroundStageKey($0.key) }
            : nil
        func rect(_ element: ElementInfo) -> CapturePixelRect? {
            CapturePixelRect.clipped(element.rect, scale: args.pixelScale, width: width, height: height)
        }
        guard let key else { return stage.flatMap(rect) }

        let element: ElementInfo
        if stage != nil {
            guard let match = runtime.stageElement(in: all, key: key) else {
                throw ToolingError.invalidArgument("--crop \(key): no element on the playground's stage has that key or path; --whole-window searches the whole window")
            }
            element = match
        } else {
            guard let match = all.first(where: {
                !$0.exiting && (matchesAuthoredKey($0.key, key) || TextUTF8Key.equalBytes($0.path, key))
            }) ?? runtime.findTraceElement(key, in: all) else {
                throw ToolingError.invalidArgument("--crop \(key): no element has that key or path")
            }
            element = match
        }
        guard let cropped = rect(element) else {
            throw ToolingError.invalidArgument("--crop \(key): the element is empty or outside the frame")
        }
        return cropped
    }

    static func clipRect<State>(
        runtime: Runtime<State>, args: ToolingArgs, width: Int, height: Int, hasSink: Bool = false
    ) throws -> CapturePixelRect? {
        guard args.captureCropRequested, hasSink || args.videoPath != nil || args.outDir != nil ||
                args.framesDir != nil || args.stripPath != nil else { return nil }
        return try snapshotRect(runtime: runtime, args: args, width: width, height: height)?.even
    }

    static func snapshotCrop<State>(_ frame: Frame, runtime: Runtime<State>, args: ToolingArgs) throws -> Frame {
        if args.snapPath == nil, !args.cropRects.isEmpty {
            // The in-memory result can include strip crops. An out-only run writes whole
            // frames, so a rectangle outside the frame cannot fail that capture.
            return (try? tileCrops(frame, cropRectsPt: args.cropRects, scale: args.pixelScale)) ?? frame
        }
        return try snapshotRect(runtime: runtime, args: args, width: frame.width, height: frame.height)?.crop(frame) ?? frame
    }

    static func clippedFrame(_ frame: Frame, rectPt: [Float], scale: Float) -> Frame? {
        CapturePixelRect.clipped(rectPt, scale: scale, width: frame.width, height: frame.height)?.crop(frame)
    }
}
