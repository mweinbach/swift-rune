// crates/rune/src/tooling/virtual_desktop/composite.rs
import Foundation
#if os(Android)
import Android
#endif
import RuneRef
#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

extension DesktopComposite {
    /// Decode before the application factory runs. A script may describe
    /// several displays, each with its own scale. The selected display's
    /// origin stays in global points even when --size crops the output.
    static func loadBackdrop(
        imagePath: String, args: ToolingArgs, scriptData: Data? = nil
    ) throws -> StartupScope.Backdrop {
        if let cached = StartupScope.current?.backdrop,
           cached.scale == args.pixelScale, cached.size == args.viewportOverride,
           TextUTF8Key.equalBytes(cached.source, imagePath),
           cached.script == args.scriptArg.map(TextUTF8Key.init) {
            return cached.image
        }
        let scale = max(0.5, args.pixelScale)
        let image = try readBackdrop(imagePath)
        let raw = try scriptData ?? args.scriptArg.map(HeadlessWindows.scriptData)
        let size = args.viewportOverride.map { (Double($0.x), Double($0.y)) }
            ?? (Double(image.width) / Double(scale), Double(image.height) / Double(scale))
        let desktop = try VirtualDesktop.fromScript(jsonData: raw, scale: Double(scale), size: size)
        let primary = desktop.primaryDisplay.frame
        let viewport = args.viewportOverride ?? Vec2(Float(primary[2]), Float(primary[3]))
        guard let (width, height) = pixels(size: (viewport.x, viewport.y), scale: scale, maxSide: maxBackdropSide) else {
            throw VirtualDesktopError.invalidBackdrop(
                "--desktop: the output, \(viewport.x)x\(viewport.y) points at --scale \(scale), must be 1 to \(maxBackdropSide) pixels a side"
            )
        }
        let rgba = fitBackdrop(rgba: image.rgba, width: image.width, height: image.height, targetSize: (width, height))
        return (width, height, rgba, desktop)
    }

    /// Loads an image at its native pixel dimensions on a single display.
    public static func loadBackdrop(
        imagePath: String, scale: Float
    ) throws -> (pixelWidth: Int, pixelHeight: Int, rgba: [UInt8], desktop: VirtualDesktop) {
        var args = ToolingArgs()
        args.pixelScale = scale
        return try loadBackdrop(imagePath: imagePath, args: args)
    }

    /// Reads, aspect-crops, scales and flattens an image over opaque black.
    public static func fitBackdrop(imagePath: String, targetSize: (Int, Int)) throws -> [UInt8] {
        let (w, h) = targetSize
        guard w > 0, h > 0, max(w, h) <= maxBackdropSide else {
            throw VirtualDesktopError.invalidBackdrop("\(imagePath): invalid target size \(w)x\(h)")
        }
        let image = try readBackdrop(imagePath)
        return fitBackdrop(rgba: image.rgba, width: image.width, height: image.height, targetSize: targetSize)
    }

    private static func readBackdrop(_ path: String) throws -> PortablePNG.DecodedImage {
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            // Use exact straight-alpha channels for PNG, including on Apple
            // platforms where a bitmap context would premultiply first.
            if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
                do { return try PortablePNG.decode(data, maxDimension: maxBackdropSide) }
                catch PortablePNG.Error.unsupportedFormat { /* try the platform image codec */ }
            }
            #if canImport(ImageIO) && canImport(CoreGraphics)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int,
                  let height = props[kCGImagePropertyPixelHeight] as? Int else {
                throw VirtualDesktopError.invalidBackdrop("\(path): cannot open image")
            }
            guard min(width, height) > 0, max(width, height) <= maxBackdropSide else {
                throw VirtualDesktopError.invalidBackdrop(
                    "\(path): \(width)x\(height) pixels; a backdrop is at most \(maxBackdropSide) pixels a side"
                )
            }
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw VirtualDesktopError.invalidBackdrop("\(path): failed to decode image")
            }
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            try rgba.withUnsafeMutableBytes { raw in
                guard let context = CGContext(
                    data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw VirtualDesktopError.invalidBackdrop("\(path): failed to allocate image buffer") }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            SurfaceAlpha.premulToStraightRGBA(&rgba, bgra: false, srgbTarget: false)
            return .init(width: width, height: height, rgba: rgba)
            #else
            let image = try DecodedImage.decode(data: data, id: "rune:desktop-backdrop", stillOnly: true)
            guard let (width, height, rgba) = image.toRGBA(),
                  min(width, height) > 0, max(width, height) <= UInt32(maxBackdropSide) else {
                throw VirtualDesktopError.invalidBackdrop("\(path): failed to decode image")
            }
            return .init(width: Int(width), height: Int(height), rgba: rgba)
            #endif
        } catch let error as VirtualDesktopError { throw error }
        catch { throw VirtualDesktopError.invalidBackdrop("\(path): \(error)") }
    }

    /// Catmull–Rom weights over the cropped image, widened for reductions.
    /// Clamp the support to the crop, then renormalize to preserve flat colors.
    private struct Samples {
        let first: Int
        var weights: [Float]

        init(source: Int, output: Int, index: Int) {
            let ratio = Float(source) / Float(output)
            let width = max(1, ratio)
            let center = (Float(index) + 0.5) * ratio
            first = max(0, Int(floor(center - 2 * width)))
            let end = min(source, Int(ceil(center + 2 * width)))
            weights = []
            weights.reserveCapacity(end - first)
            var total: Float = 0
            for i in first..<end {
                let x = abs((Float(i) - (center - 0.5)) / width)
                let weight: Float
                if x < 1 {
                    weight = 1 + (1.5 * x - 2.5) * x * x
                } else if x < 2 {
                    weight = ((-0.5 * x + 2.5) * x - 4) * x + 2
                } else {
                    weight = 0
                }
                weights.append(weight)
                total += weight
            }
            for i in weights.indices { weights[i] /= total }
        }
    }

    /// Scale straight RGBA before flattening the result in linear light.
    /// Already-flattened callers can retain the Swift byte-preserving mode.
    public static func fitBackdrop(
        rgba: [UInt8], width iw: Int, height ih: Int, targetSize: (Int, Int),
        alreadyPremultiplied: Bool = false
    ) -> [UInt8] {
        let (tw, th) = targetSize
        guard min(iw, ih, tw, th) > 0, max(iw, ih, tw, th) <= maxBackdropSide,
              rgba.count >= iw * ih * 4 else { return [] }

        let cw = min(iw, max(1, Int((Double(ih) * Double(tw) / Double(th)).rounded())))
        let ch = min(ih, max(1, Int((Double(iw) * Double(th) / Double(tw)).rounded())))
        let cropX = (iw - cw) / 2
        let cropY = (ih - ch) / 2
        var out = [UInt8](repeating: 0, count: tw * th * 4)
        if cw == tw && ch == th {
            for y in 0..<th {
                let start = ((y + cropY) * iw + cropX) * 4
                let dst = y * tw * 4
                out.replaceSubrange(dst..<(dst + tw * 4), with: rgba[start..<(start + tw * 4)])
            }
        } else {
            // Keep a single vertical-pass row. Intermediate negative lobes
            // and highlights stay unrounded until the horizontal pass finishes.
            let columns = (0..<tw).map { Samples(source: cw, output: tw, index: $0) }
            var row = [SIMD4<Float>](repeating: .zero, count: cw)
            for y in 0..<th {
                let samples = Samples(source: ch, output: th, index: y)
                for x in 0..<cw {
                    var pixel = SIMD4<Float>.zero
                    for tap in samples.weights.indices {
                        let source = ((cropY + samples.first + tap) * iw + cropX + x) * 4
                        let color = SIMD4(Float(rgba[source]), Float(rgba[source + 1]),
                                          Float(rgba[source + 2]), Float(rgba[source + 3]))
                        pixel += color * samples.weights[tap]
                    }
                    row[x] = pixel
                }
                for x in 0..<tw {
                    let samples = columns[x]
                    var pixel = SIMD4<Float>.zero
                    for tap in samples.weights.indices {
                        pixel += row[samples.first + tap] * samples.weights[tap]
                    }
                    let dst = (y * tw + x) * 4
                    for c in 0..<4 { out[dst + c] = UInt8(clamping: Int(pixel[c].rounded())) }
                }
            }
        }
        let linear = CapturePixels.srgbDecodeTable
        for p in stride(from: 0, to: out.count, by: 4) where out[p + 3] != 255 {
            if !alreadyPremultiplied {
                let alpha = Float(out[p + 3]) / 255
                for c in p..<(p + 3) {
                    out[c] = CapturePixels.byte(Color.extendedSrgbEncode(linear[Int(out[c])] * alpha))
                }
            }
            out[p + 3] = 255
        }
        return out
    }
}
