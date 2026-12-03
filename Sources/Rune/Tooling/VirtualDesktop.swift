import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef

#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

// MARK: - VirtualDisplay & VirtualDesktop (tooling/virtual_desktop/displays.rs)

public struct VirtualDisplay: Sendable, Equatable {
    public var id: UInt32
    /// `[x, y, width, height]` in global top-left logical points.
    public var frame: [Double]
    public var scale: Double
    public var primary: Bool

    public init(id: UInt32, frame: [Double], scale: Double, primary: Bool = false) {
        self.id = id
        self.frame = frame
        self.scale = scale
        self.primary = primary
    }
}

public enum VirtualDesktopError: Error, LocalizedError, Equatable {
    case invalidScript(String)
    case invalidBackdrop(String)

    public var errorDescription: String? {
        switch self {
        case .invalidScript(let msg), .invalidBackdrop(let msg):
            return msg
        }
    }
}

/// Scripted multi-display desktop for headless runs (`tooling::virtual_desktop::VirtualDesktop`).
public struct VirtualDesktop: Sendable, Equatable {
    public var displays: [VirtualDisplay]
    public var pointer: (Double, Double)?

    public init(displays: [VirtualDisplay], pointer: (Double, Double)? = nil) {
        self.displays = displays
        self.pointer = pointer
    }

    public static func == (lhs: VirtualDesktop, rhs: VirtualDesktop) -> Bool {
        lhs.displays == rhs.displays
            && lhs.pointer?.0 == rhs.pointer?.0
            && lhs.pointer?.1 == rhs.pointer?.1
    }

    /// Single 1920x1080-pixel display matching the headless factory default.
    public static func single(scale: Double) -> VirtualDesktop {
        let s = max(scale, 0.5)
        return VirtualDesktop(
            displays: [VirtualDisplay(id: 1, frame: [0.0, 0.0, 1920.0 / s, 1080.0 / s], scale: s, primary: true)],
            pointer: nil
        )
    }

    /// Parses `"displays"` and `"pointer"` from a `--script` JSON object or Data.
    public static func fromScript(jsonData: Data?, scale: Double, size: (Double, Double)? = nil) throws -> VirtualDesktop {
        guard let jsonData else {
            return try fromScript(object: nil, scale: scale, size: size)
        }
        let parsed = try JSONSerialization.jsonObject(with: jsonData, options: [])
        return try fromScript(object: parsed, scale: scale, size: size)
    }

    public static func fromScript(object: Any?, scale: Double, size: (Double, Double)? = nil) throws -> VirtualDesktop {
        var desktop = single(scale: scale)
        if let (w, h) = size {
            desktop.displays[0].frame = [0.0, 0.0, w, h]
        }
        guard let dict = object as? [String: Any] else {
            return desktop
        }

        if let rawDisplays = dict["displays"] {
            guard let list = rawDisplays as? [[String: Any]] else {
                throw VirtualDesktopError.invalidScript("script: \"displays\" must be an array")
            }
            if list.isEmpty {
                throw VirtualDesktopError.invalidScript("script: \"displays\" is empty")
            }
            var parsedDisplays: [VirtualDisplay] = []
            parsedDisplays.reserveCapacity(list.count)
            for (i, d) in list.enumerated() {
                guard let rawFrame = d["frame"] as? [Any], rawFrame.count == 4,
                      let x = (rawFrame[0] as? NSNumber)?.doubleValue,
                      let y = (rawFrame[1] as? NSNumber)?.doubleValue,
                      let w = (rawFrame[2] as? NSNumber)?.doubleValue,
                      let h = (rawFrame[3] as? NSNumber)?.doubleValue,
                      w > 0, h > 0 else {
                    throw VirtualDesktopError.invalidScript("script: display \(i) needs \"frame\": [x, y, width, height]")
                }
                let dScale: Double
                if let rawScale = d["scale"] {
                    if rawScale is NSNull {
                        dScale = scale
                    } else if let n = rawScale as? NSNumber, n.doubleValue.isFinite, n.doubleValue > 0 {
                        dScale = n.doubleValue
                    } else {
                        throw VirtualDesktopError.invalidScript("script: display \(i) \"scale\" must be a number above 0")
                    }
                } else {
                    dScale = scale
                }
                let id = (d["id"] as? NSNumber)?.uint32Value ?? UInt32(i + 1)
                let primary = (d["primary"] as? Bool) ?? false
                parsedDisplays.append(VirtualDisplay(id: id, frame: [x, y, w, h], scale: dScale, primary: primary))
            }
            desktop.displays = parsedDisplays
        }

        if let rawPointer = dict["pointer"] {
            guard let arr = rawPointer as? [Any], arr.count == 2,
                  let px = (arr[0] as? NSNumber)?.doubleValue,
                  let py = (arr[1] as? NSNumber)?.doubleValue else {
                throw VirtualDesktopError.invalidScript("script: \"pointer\" must be [x, y]")
            }
            desktop.pointer = (px, py)
        }
        return desktop
    }

    /// Primary display (or the first display if none is marked `primary`).
    public var primaryDisplay: VirtualDisplay {
        displays.first(where: \.primary) ?? displays[0]
    }

    /// Converts desktop pixel coordinates (`WindowOptions.position`) into global logical points.
    public func toPoints(_ pixelPoint: (Int32, Int32)) -> (Float, Float) {
        let d = displayAt(pixelPoint)
        let x = Double(pixelPoint.0)
        let y = Double(pixelPoint.1)
        let px = d.frame[0] + (x - d.frame[0] * d.scale) / d.scale
        let py = d.frame[1] + (y - d.frame[1] * d.scale) / d.scale
        return (Float(px), Float(py))
    }

    /// Display containing desktop pixel point `at`, or the primary display when omitted/outside.
    public func displayAt(_ at: (Int32, Int32)?) -> VirtualDisplay {
        guard let at else { return primaryDisplay }
        let x = Double(at.0)
        let y = Double(at.1)
        func inside(_ rect: [Double]) -> Bool {
            x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
        }
        let owners = displays.filter { d in
            inside(d.frame.map { $0 * d.scale })
        }
        if let pointMatch = owners.first(where: { inside($0.frame) }) {
            return pointMatch
        }
        return owners.first ?? primaryDisplay
    }

    /// Global `[x, y, w, h]` frame where a window opens (`position` in desktop pixels, or centered on primary).
    public func openAt(position: (Int32, Int32)?, size: (Float, Float)) -> [Float] {
        if let p = position {
            let (x, y) = toPoints(p)
            return [x, y, size.0, size.1]
        }
        let d = displayAt(nil).frame.map(Float.init)
        return [
            d[0] + ((d[2] - size.0) / 2.0).rounded(),
            d[1] + ((d[3] - size.1) / 2.0).rounded(),
            size.0,
            size.1,
        ]
    }

    /// Snapshot as `DisplayInfo` matching native display descriptors.
    public func displayInfos() -> [DisplayInfo] {
        displays.map { d in
            DisplayInfo(
                id: nil,
                name: "headless",
                position: (Int32((d.frame[0] * d.scale).rounded()), Int32((d.frame[1] * d.scale).rounded())),
                size: (UInt32(max(0, (d.frame[2] * d.scale).rounded())), UInt32(max(0, (d.frame[3] * d.scale).rounded()))),
                scale: d.scale,
                primary: d.primary
            )
        }
    }

    /// Resolves `PlaceRequest` onto a virtual display and returns `(displayId, [x, y, width, height])`.
    public func place(request: PlaceRequest, size: (Float, Float)) -> (displayId: UInt32, frame: [Float]) {
        if let overlayPlacement = request.placement {
            return placeOverlay(
                requested: request.display ?? .primary,
                placement: overlayPlacement,
                size: (request.size?.x ?? size.0, request.size?.y ?? size.1)
            )
        }
        let targetIndex = resolveDisplayIndex(target: request.display ?? .primary)
        let d = displays[targetIndex]
        let w = request.size?.x ?? size.0
        let h = request.size?.y ?? size.1
        let lx = request.position?.x ?? ((Float(d.frame[2]) - w) / 2.0).rounded()
        let ly = request.position?.y ?? ((Float(d.frame[3]) - h) / 2.0).rounded()
        return (d.id, [Float(d.frame[0]) + lx, Float(d.frame[1]) + ly, w, h])
    }

    /// Resolves overlay placement onto a virtual display and returns `(displayId, [x, y, width, height])`.
    public func placeOverlay(
        requested: DisplayTarget,
        placement: OverlayPlacement?,
        size: (Float, Float)
    ) -> (displayId: UInt32, frame: [Float]) {
        let targetIndex = resolveDisplayIndex(target: requested)
        let d = displays[targetIndex]
        let local = OverlayGeometry.localRect(
            at: OverlayGeometry.Placement(size: Vec2(size.0, size.1)),
            placement: placement,
            area: Vec2(Float(d.frame[2]), Float(d.frame[3]))
        )
        return (d.id, [Float(d.frame[0]) + local[0], Float(d.frame[1]) + local[1], local[2], local[3]])
    }

    private func resolveDisplayIndex(target: DisplayTarget) -> Int {
        let requestedID: Int64?
        switch target {
        case .id(let rid):
            switch rid.native {
            case .macOS(let n): requestedID = Int64(n)
            case .other(let n): requestedID = Int64(n)
            case .wayland, nil: requestedID = nil
            }
        case .native(let nid):
            switch nid {
            case .macOS(let n): requestedID = Int64(n)
            case .other(let n): requestedID = Int64(n)
            case .wayland: requestedID = nil
            }
        case .index(let idx):
            return displays.indices.contains(idx) ? idx : 0
        case .primary, .underPointer, .named:
            requestedID = nil
        }

        let bounds = displays.map { [$0.frame[0], $0.frame[1], $0.frame[0] + $0.frame[2], $0.frame[1] + $0.frame[3]] }
        let primaryIdx = displays.firstIndex(where: \.primary)
        let requestedIdx = requestedID.flatMap { rid in displays.firstIndex(where: { Int64($0.id) == rid }) }
        let pointerPt: (Double, Double)? = (target == .underPointer) ? pointer : nil
        return OverlayGeometry.chooseDisplay(
            bounds: bounds,
            primary: primaryIdx,
            requested: requestedIdx,
            pointer: pointerPt
        ) ?? 0
    }
}

// MARK: - Backdrop & Rounded-Window Compositor (tooling/virtual_desktop/composite.rs)

public enum DesktopComposite {
    public static let keyShadow = (sigma: Float(14.0), offset: Float(14.0), opacity: Float(0.5))
    public static let normalShadow = (sigma: Float(6.0), offset: Float(5.0), opacity: Float(0.32))
    public static let maxBackdropSide: Int = 16384

    /// Validates that `size * scale` fits in `[1, maxSide]` whole pixels per side.
    public static func pixels(size: (Float, Float), scale: Float, maxSide: Int) -> (Int, Int)? {
        guard size.0.isFinite, size.1.isFinite, scale.isFinite, scale > 0 else { return nil }
        func side(_ v: Float) -> Int? {
            let px = (v * scale).rounded()
            guard px.isFinite, px >= 1.0, px <= Float(maxSide) else { return nil }
            return Int(px)
        }
        guard let w = side(size.0), let h = side(size.1) else { return nil }
        return (w, h)
    }

    /// Reads, aspect-crops, scales, and premultiplies a backdrop image file over opaque black.
    public static func fitBackdrop(imagePath: String, targetSize: (Int, Int)) throws -> [UInt8] {
        let url = URL(fileURLWithPath: imagePath)
        let (w, h) = targetSize
        guard w > 0, h > 0, max(w, h) <= maxBackdropSide else {
            throw VirtualDesktopError.invalidBackdrop("\(imagePath): invalid target size \(w)x\(h)")
        }

        #if canImport(ImageIO) && canImport(CoreGraphics)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw VirtualDesktopError.invalidBackdrop("\(imagePath): cannot open image")
        }
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let iw = props[kCGImagePropertyPixelWidth] as? Int,
           let ih = props[kCGImagePropertyPixelHeight] as? Int {
            if max(iw, ih) > maxBackdropSide {
                throw VirtualDesktopError.invalidBackdrop(
                    "\(imagePath): \(iw)x\(ih) pixels; a backdrop is at most \(maxBackdropSide) pixels a side"
                )
            }
        }
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw VirtualDesktopError.invalidBackdrop("\(imagePath): failed to decode image")
        }
        let iw = cgImage.width
        let ih = cgImage.height
        if max(iw, ih) > maxBackdropSide {
            throw VirtualDesktopError.invalidBackdrop(
                "\(imagePath): \(iw)x\(ih) pixels; a backdrop is at most \(maxBackdropSide) pixels a side"
            )
        }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var srcRGBA = [UInt8](repeating: 0, count: iw * ih * 4)
        let srcCtx = srcRGBA.withUnsafeMutableBytes { raw -> CGContext? in
            CGContext(
                data: raw.baseAddress,
                width: iw,
                height: ih,
                bitsPerComponent: 8,
                bytesPerRow: iw * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
        guard let srcCtx else {
            throw VirtualDesktopError.invalidBackdrop("\(imagePath): failed to allocate image buffer")
        }
        srcCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: iw, height: ih))
        return fitBackdrop(rgba: srcRGBA, width: iw, height: ih, targetSize: targetSize, alreadyPremultiplied: true)
        #else
        let image = try readBackdropPNG(url)
        return fitBackdrop(rgba: image.rgba, width: image.width, height: image.height, targetSize: targetSize)
        #endif
    }

    /// Loads a `--desktop` backdrop PNG at its native pixel dimensions and creates a matching 1-display `VirtualDesktop`.
    public static func loadBackdrop(
        imagePath: String,
        scale: Float
    ) throws -> (pixelWidth: Int, pixelHeight: Int, rgba: [UInt8], desktop: VirtualDesktop) {
        let validScale = max(0.5, scale)
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let url = URL(fileURLWithPath: imagePath)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw VirtualDesktopError.invalidBackdrop("\(imagePath): cannot open image")
        }
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw VirtualDesktopError.invalidBackdrop("\(imagePath): failed to decode image")
        }
        let iw = cgImage.width
        let ih = cgImage.height
        guard iw > 0, ih > 0, max(iw, ih) <= maxBackdropSide else {
            throw VirtualDesktopError.invalidBackdrop("\(imagePath): invalid backdrop size \(iw)x\(ih)")
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var srcRGBA = [UInt8](repeating: 0, count: iw * ih * 4)
        let srcCtx = srcRGBA.withUnsafeMutableBytes { raw -> CGContext? in
            CGContext(
                data: raw.baseAddress,
                width: iw,
                height: ih,
                bitsPerComponent: 8,
                bytesPerRow: iw * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
        guard let srcCtx else {
            throw VirtualDesktopError.invalidBackdrop("\(imagePath): failed to allocate image buffer")
        }
        srcCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: iw, height: ih))
        let rgba = fitBackdrop(rgba: srcRGBA, width: iw, height: ih, targetSize: (iw, ih), alreadyPremultiplied: true)
        #else
        let image = try readBackdropPNG(URL(fileURLWithPath: imagePath))
        let iw = image.width
        let ih = image.height
        let rgba = fitBackdrop(rgba: image.rgba, width: iw, height: ih, targetSize: (iw, ih))
        #endif
        let display = VirtualDisplay(
            id: 1,
            frame: [0.0, 0.0, Double(iw) / Double(validScale), Double(ih) / Double(validScale)],
            scale: Double(validScale),
            primary: true
        )
        return (iw, ih, rgba, VirtualDesktop(displays: [display]))
    }

    #if !canImport(ImageIO) || !canImport(CoreGraphics)
    private static func readBackdropPNG(_ url: URL) throws -> PortablePNG.DecodedImage {
        do {
            return try PortablePNG.decode(Data(contentsOf: url), maxDimension: maxBackdropSide)
        } catch {
            throw VirtualDesktopError.invalidBackdrop("\(url.path): \(error)")
        }
    }
    #endif
    /// Crops `rgba` (`width x height`) to `targetSize`'s aspect ratio, scales, and returns opaque RGBA8.
    public static func fitBackdrop(
        rgba: [UInt8],
        width iw: Int,
        height ih: Int,
        targetSize: (Int, Int),
        alreadyPremultiplied: Bool = false
    ) -> [UInt8] {
        let (tw, th) = targetSize
        guard iw > 0, ih > 0, tw > 0, th > 0, rgba.count >= iw * ih * 4 else { return [] }

        let cw: Int
        let ch: Int
        if Int64(iw) * Int64(th) > Int64(ih) * Int64(tw) {
            cw = max(1, min(iw, Int((Double(ih) * Double(tw) / Double(th)).rounded())))
            ch = ih
        } else {
            cw = iw
            ch = max(1, min(ih, Int((Double(iw) * Double(th) / Double(tw)).rounded())))
        }
        let cropX = (iw - cw) / 2
        let cropY = (ih - ch) / 2

        var out = [UInt8](repeating: 255, count: tw * th * 4)
        for dy in 0..<th {
            let syFloat = (cw == tw && ch == th) ? Double(cropY + dy) : (Double(cropY) + (Double(dy) + 0.5) * Double(ch) / Double(th) - 0.5)
            let sy0 = max(0, min(ih - 1, Int(floor(syFloat))))
            let sy1 = max(0, min(ih - 1, sy0 + 1))
            let fy = max(0.0, min(1.0, syFloat - Double(sy0)))

            for dx in 0..<tw {
                let sxFloat = (cw == tw && ch == th) ? Double(cropX + dx) : (Double(cropX) + (Double(dx) + 0.5) * Double(cw) / Double(tw) - 0.5)
                let sx0 = max(0, min(iw - 1, Int(floor(sxFloat))))
                let sx1 = max(0, min(iw - 1, sx0 + 1))
                let fx = max(0.0, min(1.0, sxFloat - Double(sx0)))

                func sample(_ x: Int, _ y: Int, _ chIdx: Int) -> Double {
                    let base = (y * iw + x) * 4
                    let cByte = rgba[base + chIdx]
                    if alreadyPremultiplied { return Double(cByte) }
                    let aByte = rgba[base + 3]
                    if aByte == 255 { return Double(cByte) }
                    if aByte == 0 { return 0.0 }
                    // Premultiply over black in linear light (`virtual_desktop/composite.rs::fit_backdrop`, #1212).
                    let alpha = Float(aByte) / 255.0
                    let lin = DragImage.srgbDecode(Float(cByte) / 255.0) * alpha
                    return Double(DragImage.srgbEncode(min(1.0, max(0.0, lin))) * 255.0)
                }

                let dst = (dy * tw + dx) * 4
                for cIdx in 0..<3 {
                    let c00 = sample(sx0, sy0, cIdx)
                    let c10 = sample(sx1, sy0, cIdx)
                    let c01 = sample(sx0, sy1, cIdx)
                    let c11 = sample(sx1, sy1, cIdx)
                    let top = c00 + (c10 - c00) * fx
                    let bot = c01 + (c11 - c01) * fx
                    let val = top + (bot - top) * fy
                    out[dst + cIdx] = UInt8(max(0, min(255, Int(val.rounded()))))
                }
                out[dst + 3] = 255
            }
        }
        return out
    }

    /// Software-composites visible rounded windows (and soft drop shadows) over `backdropRGBA`
    /// matching `virtual_desktop/composite.rs` (`DOWN = 4` separable mask blur in linear light).
    public static func compositeFrame(
        backdropRGBA: [UInt8],
        width: Int,
        height: Int,
        scale: Float,
        windows: [(rgba: [UInt8], width: Int, height: Int, originPx: (Float, Float), cornerRadiusPx: Float, hasShadow: Bool, isKey: Bool)]
    ) -> Frame {
        @inline(__always)
        func srgbByteToLinear(_ u: UInt8) -> Float {
            let c = Float(u) / 255.0
            return c <= 0.04045 ? (c / 12.92) : powf((c + 0.055) / 1.055, 2.4)
        }
        @inline(__always)
        func linearToSrgbByte(_ l: Float) -> UInt8 {
            let c = max(0.0, min(1.0, l))
            let s = c <= 0.0031308 ? (c * 12.92) : (1.055 * powf(c, 1.0 / 2.4) - 0.055)
            return UInt8(max(0, min(255, Int((s * 255.0).rounded()))))
        }

        let srgbToLin: [Float] = (0..<256).map { srgbByteToLinear(UInt8($0)) }

        var outLin = [Float](repeating: 0, count: width * height * 4)
        let copyCount = min(backdropRGBA.count, width * height * 4)
        for i in stride(from: 0, to: copyCount - 3, by: 4) {
            outLin[i + 0] = srgbToLin[Int(backdropRGBA[i + 0])]
            outLin[i + 1] = srgbToLin[Int(backdropRGBA[i + 1])]
            outLin[i + 2] = srgbToLin[Int(backdropRGBA[i + 2])]
            outLin[i + 3] = Float(backdropRGBA[i + 3]) / 255.0
        }

        func roundedSDF(_ px: Float, _ py: Float, _ w: Float, _ h: Float, _ radius: Float) -> Float {
            let hx = w * 0.5
            let hy = h * 0.5
            let r = min(radius, min(hx, hy))
            let qx = abs(px - hx) - hx + r
            let qy = abs(py - hy) - hy + r
            let outside = hypot(max(qx, 0), max(qy, 0))
            let inside = min(max(qx, qy), 0)
            return outside + inside - r
        }

        let down = 4
        let downF = Float(down)

        for win in windows {
            let ww = Float(win.width)
            let wh = Float(win.height)
            let ox = win.originPx.0
            let oy = win.originPx.1

            if win.hasShadow {
                let (sigmaPt, offsetPt, opacity) = win.isKey ? keyShadow : normalShadow
                let pad = Int(ceil((keyShadow.sigma * scale * 3.0) / downF)) * down
                let maskW = max(1, (win.width + 2 * pad + down - 1) / down)
                let maskH = max(1, (win.height + 2 * pad + down - 1) / down)
                var mask0 = [Float](repeating: 0, count: maskW * maskH)
                for my in 0..<maskH {
                    for mx in 0..<maskW {
                        let baseX = mx * down - pad
                        let baseY = my * down - pad
                        var sum: Float = 0.0
                        for yy in 0..<down {
                            let qy = baseY + yy
                            guard qy >= 0 && qy < win.height else { continue }
                            let cy = Float(qy) + 0.5
                            for xx in 0..<down {
                                let qx = baseX + xx
                                guard qx >= 0 && qx < win.width else { continue }
                                let srcA = Float(win.rgba[(qy * win.width + qx) * 4 + 3]) / 255.0
                                let cov = max(0, min(1, 0.5 - roundedSDF(Float(qx) + 0.5, cy, ww, wh, win.cornerRadiusPx)))
                                sum += srcA * cov
                            }
                        }
                        mask0[my * maskW + mx] = sum / 16.0
                    }
                }

                let sigmaMask = max(sigmaPt * scale / downF, 0.5)
                let rad = Int(ceil(sigmaMask * 3.0))
                var weights = [Float](repeating: 0, count: 2 * rad + 1)
                var weightTotal: Float = 0.0
                for k in -rad...rad {
                    let wt = expf(-Float(k * k) / (2.0 * sigmaMask * sigmaMask))
                    weights[k + rad] = wt
                    weightTotal += wt
                }

                var mask1 = [Float](repeating: 0, count: maskW * maskH)
                for y in 0..<maskH {
                    let row = y * maskW
                    for x in 0..<maskW {
                        var sum: Float = 0.0
                        for k in -rad...rad {
                            let qx = x + k
                            if qx >= 0 && qx < maskW {
                                sum += weights[k + rad] * mask0[row + qx]
                            }
                        }
                        mask1[row + x] = sum / weightTotal
                    }
                }
                for y in 0..<maskH {
                    let row = y * maskW
                    for x in 0..<maskW {
                        var sum: Float = 0.0
                        for k in -rad...rad {
                            let qy = y + k
                            if qy >= 0 && qy < maskH {
                                sum += weights[k + rad] * mask1[qy * maskW + x]
                            }
                        }
                        mask0[row + x] = sum / weightTotal
                    }
                }

                let offY = offsetPt * scale
                let padF = Float(pad)
                let minX = max(0, Int(floor(ox - padF)))
                let minY = max(0, Int(floor(oy + offY - padF)))
                let maxX = min(width - 1, Int(ceil(ox + ww + padF)) - 1)
                let maxY = min(height - 1, Int(ceil(oy + offY + wh + padF)) - 1)
                if minX <= maxX && minY <= maxY {
                    @inline(__always)
                    func sampleMask(_ mx: Int, _ my: Int) -> Float {
                        (mx >= 0 && mx < maskW && my >= 0 && my < maskH) ? mask0[my * maskW + mx] : 0.0
                    }
                    for y in minY...maxY {
                        let myF = (Float(y) + 0.5 - (oy + offY) + padF) / downF - 0.5
                        let y0 = Int(floor(myF))
                        let fy = myF - Float(y0)
                        for x in minX...maxX {
                            let mxF = (Float(x) + 0.5 - ox + padF) / downF - 0.5
                            let x0 = Int(floor(mxF))
                            let fx = mxF - Float(x0)
                            let m00 = sampleMask(x0, y0)
                            let m10 = sampleMask(x0 + 1, y0)
                            let m01 = sampleMask(x0, y0 + 1)
                            let m11 = sampleMask(x0 + 1, y0 + 1)
                            let mVal = (m00 * (1 - fx) + m10 * fx) * (1 - fy) + (m01 * (1 - fx) + m11 * fx) * fy
                            let sa = max(0.0, min(1.0, mVal * opacity))
                            if sa > 0.0 {
                                let dst = (y * width + x) * 4
                                let inv = 1.0 - sa
                                outLin[dst + 0] *= inv
                                outLin[dst + 1] *= inv
                                outLin[dst + 2] *= inv
                            }
                        }
                    }
                }
            }

            let minX = max(0, Int(floor(ox)))
            let minY = max(0, Int(floor(oy)))
            let maxX = min(width - 1, Int(ceil(ox + ww)) - 1)
            let maxY = min(height - 1, Int(ceil(oy + wh)) - 1)
            guard minX <= maxX && minY <= maxY else { continue }

            for y in minY...maxY {
                let wy = Int((Float(y) - oy).rounded(.towardZero))
                guard wy >= 0 && wy < win.height else { continue }
                let ly = Float(y) + 0.5 - oy
                for x in minX...maxX {
                    let wx = Int((Float(x) - ox).rounded(.towardZero))
                    guard wx >= 0 && wx < win.width else { continue }
                    let lx = Float(x) + 0.5 - ox
                    let cov = max(0, min(1, 0.5 - roundedSDF(lx, ly, ww, wh, win.cornerRadiusPx)))
                    if cov <= 0.0 { continue }

                    let srcIdx = (wy * win.width + wx) * 4
                    let sr = srgbToLin[Int(win.rgba[srcIdx + 0])] * cov
                    let sg = srgbToLin[Int(win.rgba[srcIdx + 1])] * cov
                    let sb = srgbToLin[Int(win.rgba[srcIdx + 2])] * cov
                    let sa = (Float(win.rgba[srcIdx + 3]) / 255.0) * cov
                    let dstIdx = (y * width + x) * 4
                    let inv = 1.0 - sa
                    outLin[dstIdx + 0] = sr + outLin[dstIdx + 0] * inv
                    outLin[dstIdx + 1] = sg + outLin[dstIdx + 1] * inv
                    outLin[dstIdx + 2] = sb + outLin[dstIdx + 2] * inv
                    outLin[dstIdx + 3] = 1.0
                }
            }
        }

        var out = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            out[i + 0] = linearToSrgbByte(outLin[i + 0])
            out[i + 1] = linearToSrgbByte(outLin[i + 1])
            out[i + 2] = linearToSrgbByte(outLin[i + 2])
            out[i + 3] = 255
        }
        return Frame(width: width, height: height, rgba: out)
    }
}

// MARK: - Window Life & Reopen (window/life.rs, platform/reopen.rs)

public struct DesktopReopenCandidate: Sendable, Equatable {
    public var reopenable: Bool
    public var visible: Bool
    public var minimized: Bool
    public var hiddenAt: UInt64?
    public var main: Bool

    public init(
        reopenable: Bool = true,
        visible: Bool,
        minimized: Bool = false,
        hiddenAt: UInt64? = nil,
        main: Bool = false
    ) {
        self.reopenable = reopenable
        self.visible = visible
        self.minimized = minimized
        self.hiddenAt = hiddenAt
        self.main = main
    }
}

public enum DesktopReopen {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counter: UInt64 = 0

    /// Monotonically increasing hide timestamp (`platform::reopen::stamp`).
    public static func stamp() -> UInt64 {
        lock.lock()
        counter += 1
        let value = counter
        lock.unlock()
        return value
    }

    public static func hasVisible(_ windows: [DesktopReopenCandidate]) -> Bool {
        windows.contains { $0.reopenable && $0.visible }
    }

    public static func target(_ windows: [DesktopReopenCandidate]) -> Int? {
        if hasVisible(windows) { return nil }
        let ok = windows.enumerated().filter { $0.element.reopenable }
        if let minIdx = ok.first(where: { $0.element.minimized })?.offset {
            return minIdx
        }
        if let lastHidden = ok.compactMap({ item -> (stamp: UInt64, index: Int)? in
            guard let h = item.element.hiddenAt else { return nil }
            return (h, item.offset)
        }).max(by: { $0.stamp < $1.stamp }) {
            return lastHidden.index
        }
        return ok.first(where: { $0.element.main })?.offset
    }

    public static func appKitHandles(sent: Bool, appKitSeesVisible: Bool) -> Bool {
        !sent || appKitSeesVisible
    }
}

public enum DesktopWindowLife: Equatable, Sendable {
    case unopened
    case shown
    case hidden(at: UInt64)
    case finished

    public var isShown: Bool {
        if case .shown = self { return true }
        return false
    }

    public var isFinished: Bool {
        if case .finished = self { return true }
        return false
    }

    public var hiddenAt: UInt64? {
        if case .hidden(let at) = self { return at }
        return nil
    }

    @discardableResult
    public mutating func show() -> Bool {
        guard !isFinished, !isShown else { return false }
        self = .shown
        return true
    }

    public mutating func hide(_ stampFn: () -> UInt64 = DesktopReopen.stamp) {
        guard isShown else { return }
        self = .hidden(at: stampFn())
    }

    @discardableResult
    public mutating func closes(keepRunning: Bool, headless: Bool = true) -> Bool {
        _ = (keepRunning, headless)
        guard !isFinished else { return false }
        return true
    }

    public mutating func finish() {
        self = .finished
    }
}

// MARK: - Desk State Machine & Members (tooling/virtual_desktop.rs, window.rs)

public struct DesktopFocus: Equatable, Sendable {
    public var keyIndex: Int?
    public var active: Bool

    public init(keyIndex: Int? = nil, active: Bool = true) {
        self.keyIndex = keyIndex
        self.active = active
    }

    public var focusedIndex: Int? {
        active ? keyIndex : nil
    }
}

public enum DesktopPointerState: Equatable, Sendable {
    case out
    case over(Int)
    case pressed(Int)

    public var windowIndex: Int? {
        switch self {
        case .out: return nil
        case .over(let i), .pressed(let i): return i
        }
    }
}

public enum DesktopFilesState: Equatable, Sendable {
    case none
    case over(Int)

    public var windowIndex: Int? {
        switch self {
        case .none: return nil
        case .over(let i): return i
        }
    }
}

public struct DesktopChanges: Equatable, Sendable {
    public var front: Bool
    public var keys: Bool

    public init(front: Bool = false, keys: Bool = false) {
        self.front = front
        self.keys = keys
    }
}

public enum DesktopInputKind: Equatable, Sendable {
    case move
    case down(PointerButton = .primary, Mods = .none)
    case up(PointerButton = .primary, Mods = .none)
    case leave
    case scroll(dx: Float, dy: Float)
    case wheel(dx: Float, dy: Float, mods: Mods = .none)
    case wheelEvent(WheelEvent)
    case magnify(MagnifyEvent)
    case rotate(RotateEvent)
    case smartMagnify
    case fling(vx: Float, vy: Float)
    case keyDown(KeyEvent)
    case fileDrop(FileDropPhase)
    case pointerMotion(dx: Float, dy: Float)

    public var isDown: Bool {
        if case .down = self { return true }
        return false
    }

    public var isUp: Bool {
        if case .up = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .move: return "Move"
        case .down: return "Down"
        case .up: return "Up"
        case .leave: return "Leave"
        case .scroll, .wheel, .wheelEvent: return "Wheel"
        case .magnify: return "Magnify"
        case .rotate: return "Rotate"
        case .smartMagnify: return "SmartMagnify"
        case .fling: return "Fling"
        case .keyDown: return "Key"
        case .fileDrop: return "Files"
        case .pointerMotion: return "PointerMotion"
        }
    }
}

public protocol DesktopMember: AnyObject {
    var key: String { get }
    var frame: [Float] { get }
    var visible: Bool { get }
    var clickThrough: Bool { get }
    var onTop: Bool { get }
    var cornerRadius: Float { get }
    var hasShadow: Bool { get }

    func start(desktop: VirtualDesktop)
    func drain(desktop: VirtualDesktop, t: Double) -> DesktopChanges
    var hasPending: Bool { get }
    var isStale: Bool { get }
    func advance(dt: Double)
    func setFocused(_ focused: Bool)
    func resizeBy(dw: Float, dh: Float)
    func input(_ kind: DesktopInputKind, at localPt: (Float, Float))
    func leave()
    func find(key: String) -> (Float, Float)?
    func pointer() -> (Float, Float)?
    func reopenCandidate() -> DesktopReopenCandidate
    func runReopenHook(hasVisibleWindows: Bool) -> Bool
    func reopen() -> DesktopChanges
    func runPowerHook(_ event: PowerEvent)
    func closeRequested()
    func quitRequested() -> QuitResponse?
    func quitRequested(reason: QuitReason) -> QuitResponse?
    func isFileDialogOpen() -> Bool
    func resolveFileDialog(_ url: URL?) throws
    func resolveFileDialogFiles(_ urls: [URL]?) throws
    func backdropDark() -> Bool?
    func treeJSON(at t: Double) -> [String: Any]
    func renderFrame(scale: Float) -> Frame?
    /// True after a non-`keepRunning` window closed permanently (`Member::finished`, `d4cf8549d`).
    var isFinished: Bool { get }
    /// Runs `on_ready` once under `--realtime` (`Member::run_on_ready`, `d4cf8549d`).
    func runOnReady()
    /// Windows this member's `Tx` / `AppHandle` opened over its shared state (`b7c08e2ae`).
    var hasPendingSharedWindows: Bool { get }
    func takePendingSharedWindows() -> [AnyWindowSpec]
}

public extension DesktopMember {
    var isFinished: Bool { false }
    func runOnReady() {}
    var hasPendingSharedWindows: Bool { false }
    func takePendingSharedWindows() -> [AnyWindowSpec] { [] }
    func resizeBy(dw: Float, dh: Float) {}
    func runPowerHook(_ event: PowerEvent) {}
    func closeRequested() {}
    func quitRequested() -> QuitResponse? { nil }
    func quitRequested(reason: QuitReason) -> QuitResponse? { quitRequested() }
    func isFileDialogOpen() -> Bool { false }
    func resolveFileDialog(_ url: URL?) throws {}
    func resolveFileDialogFiles(_ urls: [URL]?) throws {}
}

private protocol DesktopCaptureWindow: AnyObject {
    var captureRenderer: OffscreenGPURenderer? { get set }
    func capture(scale: Float, gpu: OffscreenGPURenderer?) throws -> Frame
}

/// A desktop window whose `WindowHandle` requests drain headless (`d4cf8549d`).
private protocol DesktopHandleHost: AnyObject {
    func attachHostHandle(_ handle: WindowHandle)
}

extension DesktopWindow: DesktopHandleHost {
    fileprivate func attachHostHandle(_ handle: WindowHandle) { hostHandle = handle }
}

/// A desktop window `--script` `focus_key` can focus (`Kind::FocusKey`, `da870c76f`).
private protocol DesktopFocusKeyTarget: AnyObject {
    func scriptFocusKey(_ key: String, ring: Bool)
}

extension DesktopWindow: DesktopFocusKeyTarget {
    fileprivate func scriptFocusKey(_ key: String, ring: Bool) {
        runtime.scriptFocusKey(key, ring: ring)
    }
}

private final class DesktopWakeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set(_ value: Bool) {
        lock.lock()
        flag = value
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        let v = flag
        lock.unlock()
        return v
    }
}

/// Real `Runtime<State>` window member for `VirtualDesk` (`tooling::virtual_desktop::Window`).
public final class DesktopWindow<State>: DesktopMember, DesktopCaptureWindow {
    public let key: String
    public let runtime: Runtime<State>
    public private(set) var frame: [Float]
    public private(set) var life: DesktopWindowLife
    public let clickThrough: Bool
    public private(set) var onTop: Bool
    public let cornerRadius: Float
    public let hasShadow: Bool
    public let keepRunning: Bool
    public let isPanel: Bool
    public let isMain: Bool
    public let position: (Int32, Int32)?

    private var currentTime: Double = 0
    private var lastScene: RefScene?
    private var capturedSurfaces: Result<[RefSurfaceDraw], any Error> = .success([])
    fileprivate weak var captureRenderer: OffscreenGPURenderer?
    private var lastProductionFrame: Result<RenderFrame, any Error>?
    private let compositor: AnyCompositor<State>?
    private var lastCompositedTime: Double?
    private var pendingClose = false
    private let appShared: AppShared<State>?
    private var shortcutGuard: ShortcutGuard?
    private let onCloseHook: ((inout State, inout Tx) -> Bool)?
    private let onCloseRequestHook: ((inout State, inout Tx) -> CloseResponse)?
    private let onQuitRequestHook: ((inout State, QuitReason, inout Tx) -> QuitResponse)?
    private let onPowerHook: ((inout State, PowerEvent, inout Tx) -> Void)?
    private let onReopenHook: ((inout State, Bool, inout Tx) -> Bool)?
    private var onReadyHook: ((WindowHandle) -> Void)?
    /// The handle `RuneMultiWindow.openWindow` returned, whose requests queue headless (`d4cf8549d`).
    internal var hostHandle: WindowHandle?
    private let waker: Waker
    private let sharedWakeFlag: DesktopWakeFlag
    public var resizeAnchor: ResizeAnchor
    public var sizeLimits: ((Float, Float), (Float, Float)?)
    /// `Tx.setWindowAspectRatio` / `App.aspectRatio`, latched per turn (`2a85fdc73`).
    public private(set) var aspectRatio: (Float, Float)?
    private var visibleWorkArea: [Float] = [0, 0, 1920, 1080]

    public init(
        key: String = "main",
        spec: AppWindowSpec<State>,
        scale: Float = 2.0,
        dark: Bool = true,
        isMain: Bool = true,
        onClose: ((inout State, inout Tx) -> Bool)? = nil,
        onFocus: ((inout State, Bool, inout Tx) -> Void)? = nil,
        tabVisitsControls: Bool = false
    ) {
        self.key = key
        #if os(macOS)
        self.compositor = spec.compositor
        #elseif os(Linux) || os(Windows)
        self.compositor = spec.desktopBuilder?.compositorValue
        #else
        self.compositor = nil
        #endif
        let wakeFlag = DesktopWakeFlag()
        self.sharedWakeFlag = wakeFlag
        let w = Waker { wakeFlag.set(true) }
        self.waker = w
        let validScale = max(0.5, scale)
        let logicalSize: Vec2
        if let phys = spec.options.physicalSize {
            logicalSize = Vec2(
                max(1.0, Float(phys.0) / validScale),
                max(1.0, Float(phys.1) / validScale)
            )
        } else {
            logicalSize = spec.appSpec.size
        }
        let rt = Runtime<State>(
            state: spec.appSpec.makeState(),
            viewport: logicalSize,
            pixelScale: validScale,
            systemDark: spec.appSpec.dark ?? dark,
            waker: w,
            onKey: spec.appSpec.onKey,
            view: spec.appSpec.view
        )
        rt.windowTitle = spec.appSpec.title
        rt.srgbBlend = spec.appSpec.srgbBlend
        rt.poll = spec.appSpec.poll
        rt.onAppFileDrop = spec.appSpec.onFileDrop
        rt.onFileDrop = spec.appSpec.onFileDropPhase
        rt.fitHeight = spec.fitContentHeight
        rt.tabVisitsControls = tabVisitsControls
        // The capture presets (`RUNE_CONTRAST`, `RUNE_INCREASE_CONTRAST`) as `tooling::runtime_for` applies them (#981).
        rt.applyCapturePresets()
        spec.configureRuntime?(rt)
        // `b7c08e2ae`: a primary app with `App.sharedWindow` windows shares its state with them.
        rt.linkPrimarySharedState(owner: spec.appShared, waker: w)
        spec.appShared?.setWaker(w)
        if spec.appSpec.dark != nil {
            rt.setSystemDark(spec.appSpec.dark!)
        } else {
            rt.setSystemDark(dark)
        }
        rt.setViewport(logicalSize, pixelScale: validScale)
        #if os(Windows)
        rt.setHeadlessWindowsTitlebar(spec.titlebar, borderless: spec.options.borderless || spec.chrome.borderless)
        #else
        let resolvedChrome = spec.titlebar?.macChrome(spec.chrome) ?? spec.chrome
        if resolvedChrome.fullSizeContent && !(spec.options.borderless || spec.chrome.borderless) {
            rt.cxSettings.titlebarInset = resolvedChrome.titlebarInset()
        } else {
            rt.cxSettings.titlebarInset = 0.0
        }
        #endif
        if let onClose { rt.onClose = onClose }
        if let specReopen = spec.onReopen { rt.onReopen = specReopen }
        if let onFocus { rt.onFocus = onFocus }
        self.runtime = rt
        self.appShared = spec.appShared
        if let appShared = spec.appShared {
            self.shortcutGuard = ShortcutGuard.attach(shared: appShared, wake: w, headless: true)
        }
        self.onCloseHook = rt.onClose
        self.onCloseRequestHook = spec.onCloseRequest
        self.onQuitRequestHook = spec.effectiveOnQuitRequest
        self.onPowerHook = spec.onPower
        self.onReopenHook = rt.onReopen
        self.onReadyHook = spec.onReady
        self.resizeAnchor = spec.options.resizeAnchor
        self.sizeLimits = spec.options.sizeLimits(appMin: spec.appSpec.minSize.map { ($0.x, $0.y) })
        self.aspectRatio = spec.options.aspectRatio
        self.keepRunning = spec.keepRunning
        self.isPanel = spec.macosWindow.nonactivatingPanel || spec.macosWindow.launcher
        self.isMain = isMain
        self.clickThrough = spec.options.clickThrough
        self.onTop = spec.options.alwaysOnTop
        self.hasShadow = spec.macosWindow.shadow ?? spec.options.hasShadow
        let decorated = !spec.options.borderless && !spec.options.transparent
        self.cornerRadius = spec.macosWindow.cornerRadius ?? (decorated ? 10.0 : 0.0)
        self.position = spec.options.position
        self.frame = [0, 0, logicalSize.x, logicalSize.y]
        let vis = spec.options.visible
        self.life = vis ? .shown : .unopened
    }

    public convenience init(
        key: String? = nil,
        app: App<State>,
        scale: Float = 2.0,
        dark: Bool = true,
        isMain: Bool = true
    ) {
        self.init(
            key: key ?? app.title,
            spec: AppWindowSpec(app: app),
            scale: scale,
            dark: dark,
            isMain: isMain,
            onClose: app.onCloseHook,
            onFocus: app.onFocusHook,
            tabVisitsControls: app.tabVisitsControlsEnabled
        )
    }

    public var visible: Bool { life.isShown }

    public var isFinished: Bool { life.isFinished }

    public var hasPendingSharedWindows: Bool { !life.isFinished && runtime.hasPendingSharedWindows }

    public func takePendingSharedWindows() -> [AnyWindowSpec] { runtime.takePendingSharedWindows() }

    public func runOnReady() {
        guard let ready = onReadyHook else { return }
        onReadyHook = nil
        ready(hostHandle ?? WindowHandle(key: key))
    }

    public var hasPending: Bool {
        runtime.closeWindowRequested
            || runtime.hasPendingCommit
            || runtime.hasPendingActions
            || sharedWakeFlag.get()
            || (hostHandle?.headlessPending ?? false)
    }

    public var isStale: Bool {
        runtime.hasPendingCommit || runtime.hasPendingActions
    }

    public func start(desktop: VirtualDesktop) {
        let display = desktop.displayAt(position)
        visibleWorkArea = display.frame.map(Float.init)
        var targetH = frame[3]
        if runtime.fitHeight {
            let clamped = WindowFrame.clampSize((frame[2], runtime.contentHeight() * runtime.zoom()), min: sizeLimits.0, max: sizeLimits.1)
            targetH = clamped.1
        }
        let f = desktop.openAt(position: position, size: (frame[2], targetH))
        frame = f
        runtime.viewport = Vec2(f[2], f[3])
        _ = runtime.setWindowOrigin(Vec2(f[0], f[1]))
    }

    public func drain(desktop: VirtualDesktop, t: Double) -> DesktopChanges {
        currentTime = t
        var changes = DesktopChanges()
        if let appShared {
            sharedWakeFlag.set(false)
            shortcutGuard?.drain()
            let drained = if let shortcutGuard {
                shortcutGuard.withReceiving {
                    appShared.applyStateUpdates(to: runtime, at: t)
                }
            } else {
                appShared.applyStateUpdates(to: runtime, at: t)
            }
            if let placeReq = drained.place {
                let (_, placedFrame) = desktop.place(request: placeReq, size: (frame[2], frame[3]))
                frame = placedFrame
                runtime.setViewport(Vec2(placedFrame[2], placedFrame[3]))
                _ = runtime.setWindowOrigin(Vec2(placedFrame[0], placedFrame[1]))
                if placeReq.activate {
                    changes.front = true
                    changes.keys = true
                }
            } else if let pos = drained.position {
                frame = [pos.x, pos.y, frame[2], frame[3]]
                _ = runtime.setWindowOrigin(pos)
            }
            switch drained.window {
            case .open:
                if show() {
                    changes.front = true
                    changes.keys = true
                }
            case .show:
                if show() {
                    changes.front = true
                }
            case .hide:
                hide()
            case .close:
                close()
            case .none:
                break
            }
            switch drained.activation {
            case .activate, .focus:
                if visible {
                    changes.front = true
                    changes.keys = true
                }
            case .minimize, .none:
                break
            }
        }
        if runtime.closeWindowRequested && !pendingClose {
            pendingClose = true
            close()
            pendingClose = false
        }
        // `WakeEvent::Window` / `Focus` / `Position` / `Level` queued on the handle (`d4cf8549d`).
        for queued in hostHandle?.takeHeadless() ?? [] {
            switch queued.request {
            case .open:
                if show() {
                    changes.front = true
                    changes.keys = true
                }
            case .show:
                if show() { changes.front = true }
            case .hide:
                hide()
            case .close:
                close()
            case .focus where visible:
                changes.front = true
                changes.keys = true
            case let .setPosition(x, y):
                frame = [Float(x), Float(y), frame[2], frame[3]]
                _ = runtime.setWindowOrigin(Vec2(Float(x), Float(y)))
            case .setAlwaysOnTop(let on):
                onTop = on
            default:
                break
            }
        }
        return changes
    }

    public func close() {
        guard life.closes(keepRunning: keepRunning, headless: true) else { return }
        if let hook = onCloseHook {
            var tx = Tx()
            let allow = hook(&runtime.state, &tx)
            runtime.applyHookTx(tx, at: currentTime)
            guard allow else {
                runtime.clearShellRequests()
                return
            }
        }
        hide()
        if !keepRunning {
            life.finish()
            shortcutGuard?.close()
            shortcutGuard = nil
            runtime.unlinkSharedState()
        }
        runtime.clearShellRequests()
    }

    public func hide() {
        guard life.isShown else { return }
        life.hide()
        _ = runtime.keysLost(at: currentTime)
        runtime.cancelPointer(at: currentTime)
        runtime.pointerExit(at: currentTime)
    }

    @discardableResult
    public func show() -> Bool {
        guard life.show() else { return false }
        runtime.settleReveal()
        return true
    }

    public func advance(dt: Double) {
        currentTime += dt
        if let captureRenderer {
            lastProductionFrame = Result { try captureRenderer.frame(runtime, at: currentTime) }
            lastScene = nil
        } else {
            captureReferenceScene()
            lastProductionFrame = nil
        }
        applyFitOrResize()
    }

    public static func anchoredFrame(
        from current: [Float],
        toSize nextSize: (Float, Float),
        anchor: ResizeAnchor,
        scale: Float
    ) -> [Float] {
        guard current.count == 4 else { return [0, 0, nextSize.0, nextSize.1] }
        let dw = nextSize.0 - current[2]
        let dh = nextSize.1 - current[3]
        let dx: Float
        switch anchor {
        case .topLeft, .left, .bottomLeft: dx = 0
        case .top, .center, .bottom: dx = -dw * 0.5
        case .topRight, .right, .bottomRight: dx = -dw
        }
        let dy: Float
        switch anchor {
        case .topLeft, .top, .topRight: dy = 0
        case .left, .center, .right: dy = -dh * 0.5
        case .bottomLeft, .bottom, .bottomRight: dy = -dh
        }
        let raw = [current[0] + dx, current[1] + dy, nextSize.0, nextSize.1]
        guard scale > 0 else { return raw }
        func snap(_ v: Float) -> Float { (v * scale).rounded() / scale }
        let snappedW = max(1.0, snap(raw[2]))
        let snappedH = max(1.0, snap(raw[3]))
        let snappedX: Float
        switch anchor {
        case .topRight, .right, .bottomRight:
            snappedX = snap(current[0] + current[2]) - snappedW
        case .top, .center, .bottom:
            snappedX = snap(current[0] + current[2] * 0.5 - snappedW * 0.5)
        case .topLeft, .left, .bottomLeft:
            snappedX = snap(raw[0])
        }
        let snappedY: Float
        switch anchor {
        case .bottomLeft, .bottom, .bottomRight:
            snappedY = snap(current[1] + current[3]) - snappedH
        case .left, .center, .right:
            snappedY = snap(current[1] + current[3] * 0.5 - snappedH * 0.5)
        case .topLeft, .top, .topRight:
            snappedY = snap(raw[1])
        }
        return [snappedX, snappedY, snappedW, snappedH]
    }

    private func applyFitOrResize() {
        let scale = runtime.windowScale()
        if let ratio = runtime.takeWindowAspectRatio() { aspectRatio = ratio }
        if let req = runtime.takeWindowFrameRequest(), let reqSize = req.size {
            let next: [Float]
            if let ratio = aspectRatio {
                // 2a85fdc73: shrink an oversized request at the window's aspect ratio inside the
                // display rather than clamping each axis (virtual_desktop/window.rs take_desktop_frame).
                let clamped = WindowFrame.clampSizeWithAspect(reqSize, min: sizeLimits.0, max: sizeLimits.1, aspectRatio: ratio)
                let aspect = WindowAspectConstraint(ratio: ratio, chrome: (0, 0))
                next = WindowFrame.snapAnchored(
                    WindowFrame.target(current: frame, outer: clamped, minOuter: sizeLimits.0, center: req.center,
                                       visible: visibleWorkArea, anchor: resizeAnchor, aspect: aspect),
                    scale: scale, anchor: resizeAnchor)
            } else {
                let clamped = WindowFrame.clampSize(reqSize, min: sizeLimits.0, max: sizeLimits.1)
                next = Self.anchoredFrame(from: frame, toSize: clamped, anchor: resizeAnchor, scale: scale)
            }
            frame = next
            runtime.setWindowViewport(Vec2(next[2], next[3]), pixelScale: scale)
            _ = runtime.setWindowOrigin(Vec2(next[0], next[1]))
        } else if runtime.fitHeight {
            let clamped = WindowFrame.clampSize((frame[2], runtime.contentHeight() * runtime.zoom()), min: sizeLimits.0, max: sizeLimits.1)
            if abs(clamped.1 - frame[3]) > 0.5 {
                let next = Self.anchoredFrame(from: frame, toSize: clamped, anchor: resizeAnchor, scale: scale)
                frame = next
                runtime.setWindowViewport(Vec2(next[2], next[3]), pixelScale: scale)
                _ = runtime.setWindowOrigin(Vec2(next[0], next[1]))
            }
        }
    }

    public func resizeBy(dw: Float, dh: Float) {
        let nextW = max(1, frame[2] + dw)
        let nextH = max(1, frame[3] + dh)
        frame[2] = nextW
        frame[3] = nextH
        runtime.setWindowViewport(Vec2(nextW, nextH), pixelScale: runtime.windowScale())
    }

    private func captureReferenceScene() {
        let scene = runtime.frame(at: currentTime)
        lastScene = scene
        capturedSurfaces = Result { try NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: scene.srgbBlend) }
    }

    public func setFocused(_ focused: Bool) {
        runtime.windowFocused = focused
        if let onFocus = runtime.onFocus {
            var tx = Tx()
            onFocus(&runtime.state, focused, &tx)
            runtime.applyHookTx(tx, at: currentTime)
        }
    }

    public func input(_ kind: DesktopInputKind, at localPt: (Float, Float)) {
        let zoom = max(0.1, runtime.zoom())
        let p = Vec2(localPt.0 / zoom, localPt.1 / zoom)
        switch kind {
        case .move:
            runtime.pointerMove(to: p, mods: .none, at: currentTime)
        case .down(let btn, let mods):
            runtime.pointerDown(at: p, button: btn, mods: mods, at: currentTime)
        case .up(let btn, let mods):
            runtime.pointerUp(at: p, button: btn, mods: mods, at: currentTime)
        case .leave:
            runtime.pointerExit(at: currentTime)
        case let .scroll(dx, dy):
            runtime.wheelXY(p.x, p.y, dx / zoom, dy / zoom, now: currentTime)
        case .wheel(let dx, let dy, let mods):
            runtime.wheel(WheelEvent(dx: dx / zoom, dy: dy / zoom, mods: mods), at: p, now: currentTime)
        case .wheelEvent(var event):
            event.dx /= zoom
            event.dy /= zoom
            runtime.wheel(event, at: p, now: currentTime)
        case .magnify(let event):
            runtime.magnify(event, at: p, now: currentTime)
        case .rotate(let event):
            runtime.rotate(event, at: p, now: currentTime)
        case .smartMagnify:
            runtime.smartMagnify(at: p, now: currentTime)
        case let .fling(vx, vy):
            runtime.fling(vx: vx / zoom, vy: vy / zoom, at: p, now: currentTime)
        case .keyDown(let ev):
            _ = runtime.keyDown(ev, at: currentTime)
        case .fileDrop(let phase):
            runtime.fileDrop(phase, at: currentTime)
        case let .pointerMotion(dx, dy):
            let targetIdx: Int? = {
                if let p = runtime.pressedPath, let i = runtime.nodeByPath[p], runtime.flatNodes[i].el.handlers.pointerLockHandler != nil {
                    return i
                }
                if let f = runtime.focusedPath, let i = runtime.nodeByPath[f], runtime.flatNodes[i].el.handlers.pointerLockHandler != nil {
                    return i
                }
                return runtime.flatNodes.firstIndex(where: { $0.el.handlers.pointerLockHandler != nil })
            }()
            if let targetIdx, let handler = runtime.flatNodes[targetIdx].el.handlers.pointerLockHandler {
                runtime.update(at: currentTime) { state, tx in
                    handler(&state, Vec2(dx, dy), &tx)
                }
            }
        }
    }

    public func leave() {
        runtime.pointerExit(at: currentTime)
    }

    public func find(key: String) -> (Float, Float)? {
        let zoom = runtime.zoom()
        return runtime.find(key).map { ($0.x * zoom, $0.y * zoom) }
    }

    public func pointer() -> (Float, Float)? {
        let pos = runtime.pointerPosition
        if pos.x < -5000 || pos.y < -5000 { return nil }
        let zoom = runtime.zoom()
        return (pos.x * zoom, pos.y * zoom)
    }

    public func reopenCandidate() -> DesktopReopenCandidate {
        DesktopReopenCandidate(
            reopenable: !life.isFinished && !isPanel,
            visible: life.isShown,
            minimized: false,
            hiddenAt: life.hiddenAt,
            main: isMain
        )
    }

    public func runReopenHook(hasVisibleWindows: Bool) -> Bool {
        guard !life.isFinished, let hook = onReopenHook else { return false }
        var tx = Tx()
        let handled = hook(&runtime.state, hasVisibleWindows, &tx)
        runtime.applyHookTx(tx, at: currentTime)
        return handled
    }

    public func reopen() -> DesktopChanges {
        show()
        return DesktopChanges(front: true, keys: true)
    }

    public func runPowerHook(_ event: PowerEvent) {
        guard !life.isFinished, let hook = onPowerHook else { return }
        runtime.update(at: currentTime) { state, tx in hook(&state, event, &tx) }
    }

    public func closeRequested() {
        guard life.closes(keepRunning: keepRunning, headless: true) else { return }
        if let hook = onCloseRequestHook {
            var decision: CloseResponse = .close
            runtime.update(at: currentTime) { state, tx in decision = hook(&state, &tx) }
            guard decision == .close else { return }
        }
        close()
    }

    public func quitRequested() -> QuitResponse? {
        quitRequested(reason: .user)
    }

    public func quitRequested(reason: QuitReason) -> QuitResponse? {
        guard !life.isFinished, let hook = onQuitRequestHook else { return nil }
        var decision: QuitResponse = .quit
        QuitLifecycle.withScopedQuit(.request(reason)) {
            runtime.update(at: currentTime) { state, tx in decision = hook(&state, reason, &tx) }
        }
        return decision
    }

    public func isFileDialogOpen() -> Bool {
        runtime.fileDialogJSON() != nil || runtime.hasOpenFilesDialog()
    }

    public func resolveFileDialog(_ url: URL?) throws {
        if runtime.hasOpenFilesDialog() {
            try runtime.resolveFileDialogFiles(url.map { [$0] })
            return
        }
        try runtime.resolveFileDialog(url)
    }

    public func resolveFileDialogFiles(_ urls: [URL]?) throws {
        try runtime.resolveFileDialogFiles(urls)
    }

    public func backdropDark() -> Bool? {
        runtime.backdropDark() ?? runtime.systemDark
    }

    public func treeJSON(at t: Double) -> [String: Any] {
        runtime.enrichedTreeJSON(realTime: t, applyHook: false)
    }

    public func renderFrame(scale: Float) -> Frame? {
        try? capture(scale: scale, gpu: captureRenderer ?? OffscreenGPURenderer.selected(for: ToolingArgs()))
    }

    fileprivate func capture(scale: Float, gpu: OffscreenGPURenderer?) throws -> Frame {
        let scaleChanged = runtime.pixelScale != scale
        if scaleChanged { runtime.setViewport(runtime.viewport, pixelScale: scale) }
        if let gpu {
            let frame: RenderFrame
            if !scaleChanged, captureRenderer === gpu, let lastProductionFrame {
                frame = try lastProductionFrame.get()
            } else {
                frame = try gpu.frame(runtime, at: currentTime)
            }
            if let compositor {
                let dt = Float(max(0, currentTime - (lastCompositedTime ?? currentTime)))
                let (pixels, _) = try gpu.renderOffscreen(frame, compositor: compositor, runtime: runtime, at: currentTime, dt: dt)
                lastCompositedTime = currentTime
                return pixels
            }
            return try gpu.renderOffscreen(frame)
        }
        if lastScene == nil || scaleChanged { captureReferenceScene() }
        guard let scene = lastScene else { throw OffscreenRenderError.capture("Missing virtual window scene") }
        return try RuneRef.render(scene, surfaces: capturedSurfaces.get())
    }
}

/// Multi-window z-order, focus, pointer capture, and file-drag router (`virtual_desktop::Desk`).
public final class VirtualDesk {
    public static let maxDrainPasses: Int = 8

    public var members: [any DesktopMember]
    public var zOrder: [Int]
    public var focus: DesktopFocus
    public var pointer: DesktopPointerState
    public var files: DesktopFilesState
    public var origin: (Float, Float)
    public var scale: Float
    /// Hosts `RuneMultiWindow.openWindow` windows when set (`Desk::drain_opened`, `d4cf8549d`).
    internal var openedArgs: ToolingArgs? = nil
    internal var opened = HeadlessOpenedQueue()
    /// The window `--window KEY` describes; `nil` while it waits to be opened.
    internal var selectedIndex: Int? = nil
    internal weak var openedRenderer: OffscreenGPURenderer?
    internal var dark: Bool = true
    internal var standardError: FileHandle = .standardError

    public init(
        members: [any DesktopMember],
        origin: (Float, Float) = (0, 0),
        scale: Float = 1.0
    ) {
        self.members = members
        self.zOrder = Array(members.indices)
        self.focus = DesktopFocus(keyIndex: nil, active: true)
        self.pointer = .out
        self.files = .none
        self.origin = origin
        self.scale = max(0.5, scale)
        self.zOrder.sort { !members[$0].onTop && members[$1].onTop }
        let initial = topmostVisible()
        setFocus(initial, active: true)
    }

    public func setFocus(_ keyIndex: Int?, active: Bool) {
        let next = DesktopFocus(keyIndex: keyIndex, active: active)
        let before = focus.focusedIndex
        let after = next.focusedIndex
        if before != after {
            if let i = before { members[i].setFocused(false) }
            if let i = after { members[i].setFocused(true) }
        }
        focus = next
    }

    public func setActive(_ active: Bool) {
        setFocus(focus.keyIndex, active: active)
    }

    public func bringToFront(_ index: Int) {
        zOrder.removeAll { $0 == index }
        zOrder.append(index)
        zOrder.sort { !members[$0].onTop && members[$1].onTop }
    }

    public func topmostVisible() -> Int? {
        zOrder.reversed().first { canKey($0) }
    }

    public func canKey(_ index: Int) -> Bool {
        members[index].visible && !members[index].clickThrough
    }

    public func apply(index: Int, changes: DesktopChanges) {
        if changes.front && members[index].visible { bringToFront(index) }
        if changes.keys && canKey(index) { setFocus(index, active: true) }
    }

    public func settleKey() {
        if let idx = pointer.windowIndex, !members[idx].visible {
            pointer = .out
        }
        if let k = focus.keyIndex, canKey(k) { return }
        let next = topmostVisible()
        if next != focus.keyIndex {
            setFocus(next, active: focus.active)
        }
    }

    public func drain(desktop: VirtualDesktop, t: Double) {
        for _ in 0..<Self.maxDrainPasses {
            drainOpened(desktop: desktop, startup: false)
            var i = 0
            while i < members.count {
                let changes = members[i].drain(desktop: desktop, t: t)
                apply(index: i, changes: changes)
                i += 1
            }
            settleKey()
            let more = openedArgs != nil && hasPendingOpens()
            if !more && !members.contains(where: \.hasPending) { return }
        }
    }

    /// `Desk::has_pending_opens` (`b7c08e2ae`).
    internal func hasPendingOpens() -> Bool {
        opened.hasOpened() || members.contains { !$0.isFinished && $0.hasPendingSharedWindows }
    }

    /// Hosts windows queued through `RuneMultiWindow.openWindow`, rejecting empty or already-open
    /// keys as windowed mode does; updates `selectedIndex` when one matches `--window KEY`
    /// (`Desk::drain_opened`, `d4cf8549d`).
    internal func drainOpened(desktop: VirtualDesktop, startup: Bool) {
        guard let args = openedArgs else { return }
        while hasPendingOpens() {
            var specs = opened.take()
            for m in members where !m.isFinished && m.hasPendingSharedWindows {
                specs.append(contentsOf: RuneMultiWindow.flatten(m.takePendingSharedWindows()))
            }
            if specs.isEmpty { break }
            for spec in specs {
                if spec.key.isEmpty {
                    standardError.write(Data("rune: empty window key\n".utf8))
                    continue
                }
                if members.contains(where: { !$0.isFinished && $0.key == spec.key }) {
                    standardError.write(Data("rune: a window keyed \"\(spec.key)\" is already open\n".utf8))
                    continue
                }
                guard spec.nativeHostEntry != nil else {
                    standardError.write(Data("rune: window \"\(spec.key)\" has no AppWindowSpec to host\n".utf8))
                    continue
                }
                let isTarget = args.windowName == spec.key
                let member = spec.makeHostEntry().makeDesktopMember(scale: scale, dark: dark, isMain: false)
                if let window = member as? any DesktopCaptureWindow {
                    window.captureRenderer = openedRenderer
                }
                if let handled = member as? any DesktopHandleHost {
                    handled.attachHostHandle(spec.handle)
                }
                member.start(desktop: desktop)
                let idx = members.count
                let visible = member.visible
                members.append(member)
                zOrder.append(idx)
                zOrder.sort { !members[$0].onTop && members[$1].onTop }
                if isTarget { selectedIndex = idx }
                if visible {
                    bringToFront(idx)
                    if canKey(idx) { setFocus(idx, active: true) }
                }
                if !startup {
                    members[idx].advance(dt: 0.0)
                }
            }
        }
    }

    public func catchUp(desktop: VirtualDesktop, t: Double) {
        for _ in 0..<Self.maxDrainPasses {
            var stepped = false
            for m in members where m.visible && m.isStale {
                m.advance(dt: 0.0)
                stepped = true
            }
            if !stepped { return }
            drain(desktop: desktop, t: t)
        }
    }

    public func originPx(for index: Int) -> (Float, Float) {
        let f = members[index].frame
        return (
            ((f[0] - origin.0) * scale).rounded(),
            ((f[1] - origin.1) * scale).rounded()
        )
    }

    public func originPt(for index: Int) -> (Float, Float) {
        let (x, y) = originPx(for: index)
        return (x / scale, y / scale)
    }

    public func hit(at point: (Float, Float)) -> Int? {
        zOrder.reversed().first { i in
            let m = members[i]
            let (ox, oy) = originPt(for: i)
            let f = m.frame
            return m.visible && !m.clickThrough
                && point.0 >= ox && point.1 >= oy
                && point.0 < ox + f[2] && point.1 < oy + f[3]
        }
    }

    public func find(key: String) -> (Float, Float)? {
        var order: [Int] = []
        if let k = focus.keyIndex { order.append(k) }
        for i in zOrder.reversed() where i != focus.keyIndex { order.append(i) }
        for i in order where members[i].visible {
            if let local = members[i].find(key: key) {
                let (ox, oy) = originPt(for: i)
                return (local.0 + ox, local.1 + oy)
            }
        }
        return nil
    }

    public func pointerLocation() -> (Float, Float)? {
        guard let i = pointer.windowIndex, let local = members[i].pointer() else { return nil }
        let (ox, oy) = originPt(for: i)
        return (local.0 + ox, local.1 + oy)
    }

    public func pointerInput(kind: DesktopInputKind, at point: (Float, Float)) {
        let captured: Int?
        if case .pressed(let i) = pointer, case .move = kind {
            captured = i
        } else if case .pressed(let i) = pointer, kind.isUp {
            captured = i
        } else {
            captured = nil
        }

        let target = captured ?? hit(at: point)
        if (kind == .move || kind.isDown) && pointer.windowIndex != target && captured == nil {
            if let prev = pointer.windowIndex {
                members[prev].leave()
            }
            pointer = target.map { .over($0) } ?? .out
        }
        if kind.isDown {
            pointer = target.map { .pressed($0) } ?? .out
            if let i = target {
                bringToFront(i)
                setFocus(i, active: true)
            } else {
                setActive(false)
            }
        }
        if kind.isUp, case .pressed(let i) = pointer {
            pointer = .over(i)
        }
        if let i = target {
            let (ox, oy) = originPt(for: i)
            members[i].input(kind, at: (point.0 - ox, point.1 - oy))
        }
    }

    public func fileInput(phase: FileDropPhase, at point: (Float, Float)) {
        let isLeave: Bool
        if case .exited = phase { isLeave = true } else { isLeave = false }
        let isHover: Bool
        if case .hovered = phase { isHover = true } else { isHover = false }

        let target = isLeave ? files.windowIndex : hit(at: point)
        if let old = files.windowIndex, old != target {
            members[old].input(.fileDrop(.exited), at: (0, 0))
        }
        files = (isHover ? target : nil).map { .over($0) } ?? .none
        if let i = target {
            let (ox, oy) = originPt(for: i)
            members[i].input(.fileDrop(phase), at: (point.0 - ox, point.1 - oy))
        }
    }

    public func reopen(accessory: Bool, desktop: VirtualDesktop, t: Double) {
        let candidates = members.map { $0.reopenCandidate() }
        let hasVisible = DesktopReopen.hasVisible(candidates)
        var handled = false
        for m in members {
            if m.runReopenHook(hasVisibleWindows: hasVisible) {
                handled = true
            }
        }
        if handled || accessory { return }
        drain(desktop: desktop, t: t)
        let refreshed = members.map { $0.reopenCandidate() }
        if let targetIdx = DesktopReopen.target(refreshed) {
            let changes = members[targetIdx].reopen()
            apply(index: targetIdx, changes: changes)
        }
    }

    public func stateSnapshot(for index: Int) -> (frame: [Float], visible: Bool, focused: Bool) {
        let m = members[index]
        let f = m.frame
        return (
            [f[0] - origin.0, f[1] - origin.1, f[2], f[3]],
            m.visible,
            focus.focusedIndex == index
        )
    }

    public func snapshot(for index: Int, t: Double) -> HeadlessWindowFrame {
        let st = stateSnapshot(for: index)
        return HeadlessWindowFrame(
            t: t,
            key: members[index].key,
            frame: st.frame,
            visible: st.visible,
            focused: st.focused
        )
    }

    /// Renders all visible windows in z-order and composites them over `backdropRGBA`.
    public func renderCompositeFrame(backdropRGBA: [UInt8], width: Int, height: Int) -> Frame {
        renderCompositeFrame(backdropRGBA: backdropRGBA, width: width, height: height) {
            $0.renderFrame(scale: self.scale)
        }
    }

    private func renderCompositeFrame(backdropRGBA: [UInt8], width: Int, height: Int,
                                      capture: (any DesktopMember) throws -> Frame?) rethrows -> Frame {
        let keyIndex = focus.focusedIndex
        var layers: [(rgba: [UInt8], width: Int, height: Int, originPx: (Float, Float), cornerRadiusPx: Float, hasShadow: Bool, isKey: Bool)] = []
        for i in zOrder {
            let m = members[i]
            guard m.visible, let frame = try capture(m) else { continue }
            layers.append((
                rgba: frame.rgba,
                width: frame.width,
                height: frame.height,
                originPx: originPx(for: i),
                cornerRadiusPx: m.cornerRadius * scale,
                hasShadow: m.hasShadow,
                isKey: keyIndex == i
            ))
        }
        return DesktopComposite.compositeFrame(
            backdropRGBA: backdropRGBA,
            width: width,
            height: height,
            scale: scale,
            windows: layers
        )
    }

    /// Runs a multi-window `--desktop` simulation across script events, focus/close/reopen drains,
    /// PNG compositing, `--tree` JSON export, and `HeadlessRun.publish`.
    public static func runHeadlessDesktop(
        members: [any DesktopMember],
        args: ToolingArgs,
        options: RunOptions,
        desktop: VirtualDesktop,
        backdropRGBA: [UInt8],
        width: Int,
        height: Int
    ) throws -> HeadlessRunner.Output {
        let openedGuard = HeadlessOpenedGuard()
        defer { withExtendedLifetime(openedGuard) {} }
        // `selected` is `nil` while `--window KEY` waits for `RuneMultiWindow.openWindow` (`d4cf8549d`).
        let initialSelected: Int?
        if let key = args.windowName {
            initialSelected = members.firstIndex(where: { $0.key == key })
        } else if !members.isEmpty {
            initialSelected = 0
        } else {
            throw ToolingError.invalidArgument("the app created no windows")
        }
        let missingWindow = MultiWindowError.unknownWindow(key: args.windowName ?? "", available: members.map(\.key))
        let validScale = max(0.5, args.pixelScale)
        let fps = max(1.0, args.fps)
        for m in members {
            m.start(desktop: desktop)
        }
        let captureWindows = members.compactMap { $0 as? any DesktopCaptureWindow }
        let gpu = try OffscreenGPURenderer.selected(for: args)
        for member in captureWindows { member.captureRenderer = gpu }
        let originPt = (Float(desktop.primaryDisplay.frame[0]), Float(desktop.primaryDisplay.frame[1]))
        let desk = VirtualDesk(members: members, origin: originPt, scale: validScale)
        defer {
            for member in desk.members {
                (member as? any DesktopCaptureWindow)?.captureRenderer = nil
            }
        }
        desk.selectedIndex = initialSelected
        desk.openedArgs = args
        desk.openedRenderer = gpu
        desk.dark = args.darkOverride ?? true
        desk.drainOpened(desktop: desktop, startup: true)

        let steps: [ScriptStep]
        if let scriptArg = args.scriptArg {
            let trimmed = scriptArg.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") {
                steps = try HeadlessRunner.parseScript(jsonData: Data(trimmed.utf8))
            } else {
                let raw = try Data(contentsOf: URL(fileURLWithPath: scriptArg))
                steps = try HeadlessRunner.parseScript(jsonData: raw)
            }
        } else {
            steps = []
        }
        let sortedSteps = steps.sorted { $0.t < $1.t }
        let headlessEvents = HeadlessRunner.headlessEvents(from: sortedSteps)
        var markTimes: [String: Double] = [:]
        for step in sortedSteps {
            if case .mark(let name) = step.action, markTimes[name] == nil {
                markTimes[name] = step.t
            }
        }

        let treeFrames: [(frame: Int, index: Int)] = try args.treeAt.enumerated().map { idx, specTime in
            let t: Double
            switch specTime {
            case .seconds(let sec):
                t = sec
            case .mark(let expr):
                t = try ToolingArgs.resolveMarkTime(expr, marks: markTimes)
            }
            return (frame: max(0, Int((t * fps).rounded())), index: idx)
        }

        let snapTime: Double
        if let expr = args.atMarkExpr {
            snapTime = try ToolingArgs.resolveMarkTime(expr, marks: markTimes)
        } else if let atMark = args.atMark {
            snapTime = max(0.0, (markTimes[atMark.name] ?? 0.0) + atMark.offset)
        } else if let at = args.atTime {
            snapTime = max(0.0, at)
        } else {
            snapTime = max(0.0, sortedSteps.last?.t ?? 0.0)
        }
        let snapFrame = snapTime > 0 ? max(1, Int(ceil(snapTime * fps - 1e-9))) : 0
        let maxTreeFrame = treeFrames.map(\.frame).max() ?? 0
        let stepCount = max(snapFrame, maxTreeFrame)
        let endTime = max(snapTime, Double(stepCount) / fps)

        // Initial t = 0.0 drain & render before any t > 0 script events.
        desk.drain(desktop: desktop, t: 0.0)
        desk.catchUp(desktop: desktop, t: 0.0)
        for m in desk.members where m.visible {
            m.advance(dt: 0.0)
        }
        desk.drain(desktop: desktop, t: 0.0)
        desk.catchUp(desktop: desktop, t: 0.0)

        var stepIdx = 0
        var lastDown: (Float, Float) = (0, 0)
        var dragTarget: (Float, Float)? = nil
        func resolvePoint(_ step: ScriptStep) throws -> (Float, Float) {
            switch step.position {
            case .xy(let x, let y):
                return (x, y)
            case .key(let k):
                guard let pt = desk.find(key: k) else {
                    throw ToolingError.invalidArgument("script: no element with key \"\(k)\" in a visible window")
                }
                return pt
            case let .toward(k, fraction):
                if dragTarget == nil {
                    guard let pt = desk.find(key: k) else {
                        throw ToolingError.invalidArgument("script: no element with key \"\(k)\" in a visible window")
                    }
                    dragTarget = pt
                }
                let target = dragTarget ?? lastDown
                return (
                    lastDown.0 + (target.0 - lastDown.0) * fraction,
                    lastDown.1 + (target.1 - lastDown.1) * fraction
                )
            case .relative where step.action.usesCurrentPointer:
                return desk.pointerLocation() ?? (0, 0)
            case .relative(let dx, let dy):
                return (lastDown.0 + dx, lastDown.1 + dy)
            }
        }

        func applyStep(_ step: ScriptStep, at t: Double) throws {
            desk.drain(desktop: desktop, t: t)
            let selectedIndex = desk.selectedIndex ?? 0
            if case .selectWindow(let key) = step.action {
                guard let idx = desk.members.lastIndex(where: { !$0.isFinished && $0.key == key }) else {
                    throw ToolingError.invalidArgument("script: no open window with key \"\(key)\"")
                }
                if desk.members[idx].visible { desk.bringToFront(idx) }
                if desk.canKey(idx) { desk.setFocus(idx, active: true) }
                desk.drain(desktop: desktop, t: t)
                return
            }
            if case .down = step.action { dragTarget = nil }
            let pt = try resolvePoint(step)
            switch step.action {
            case .move:
                desk.pointerInput(kind: .move, at: pt)
            case .down(let button, let mods):
                lastDown = pt
                desk.pointerInput(kind: .down(button, mods), at: pt)
            case .up(let button, let mods):
                dragTarget = nil
                desk.pointerInput(kind: .up(button, mods), at: pt)
            case let .pointerMotion(dx, dy):
                if let k = desk.focus.focusedIndex {
                    desk.members[k].input(.pointerMotion(dx: dx, dy: dy), at: (0, 0))
                }
            case let .scroll(dx, dy):
                desk.pointerInput(kind: .scroll(dx: dx, dy: dy), at: pt)
            case .wheel(let w):
                desk.pointerInput(kind: .wheelEvent(w), at: pt)
            case .magnify(let event):
                desk.pointerInput(kind: .magnify(event), at: pt)
            case .rotate(let event):
                desk.pointerInput(kind: .rotate(event), at: pt)
            case .smartMagnify:
                desk.pointerInput(kind: .smartMagnify, at: pt)
            case let .fling(vx, vy):
                desk.pointerInput(kind: .fling(vx: vx, vy: vy), at: pt)
            case .keyDown(let ev), .keyRepeat(let ev):
                if let k = desk.focus.focusedIndex {
                    desk.members[k].input(.keyDown(ev), at: (0, 0))
                }
            case let .focusKey(key, ring):
                // While another app is active, as after a click on the backdrop, keys go to it (`da870c76f`).
                if let k = desk.focus.focusedIndex, let target = desk.members[k] as? any DesktopFocusKeyTarget {
                    target.scriptFocusKey(key, ring: ring)
                }
            case .keyUp, .physical, .physicalKey, .shortcut, .paste, .ime,
                 .resize, .resizeDelta, .mark, .openUrl, .popupPick, .awaitKey, .selectWindow:
                break
            case .windowFocus(let focused):
                desk.setActive(focused)
            case .reopen:
                desk.reopen(accessory: options.accessory, desktop: desktop, t: t)
            case .power(let ev):
                for m in desk.members {
                    m.runPowerHook(ev)
                }
            case .closeRequest:
                let i = desk.focus.keyIndex ?? selectedIndex
                if desk.members.indices.contains(i) {
                    desk.members[i].closeRequested()
                }
            case .quitRequest, .quitRequestWithReason:
                let reason: QuitReason
                if case .quitRequestWithReason(let r) = step.action {
                    reason = r
                } else {
                    reason = .user
                }
                QuitLifecycle.withScopedQuit(.request(reason)) {
                    for m in desk.members {
                        if m.quitRequested(reason: reason) == .defer {
                            break
                        }
                    }
                }
            case .openFiles:
                throw ToolingError.invalidArgument("script open_files: files open in a single window's run (`--script` without a desktop)")
            case .fileDialogAnswer(let url):
                let openIdx = ([desk.focus.keyIndex].compactMap { $0 } + desk.zOrder.reversed())
                    .first(where: { desk.members[$0].isFileDialogOpen() })
                let idx = openIdx ?? desk.focus.keyIndex ?? selectedIndex
                if desk.members.indices.contains(idx) {
                    try desk.members[idx].resolveFileDialog(url)
                }
            case .fileDialogFiles(let urls):
                let openIdx = ([desk.focus.keyIndex].compactMap { $0 } + desk.zOrder.reversed())
                    .first(where: { desk.members[$0].isFileDialogOpen() })
                let idx = openIdx ?? desk.focus.keyIndex ?? selectedIndex
                if desk.members.indices.contains(idx) {
                    try desk.members[idx].resolveFileDialogFiles(urls)
                }
            case .dragFiles(let urls):
                desk.fileInput(phase: .entered(urls.map { DroppedFile(url: $0) }, at: Vec2(pt.0, pt.1)), at: pt)
            case .dropFiles(let urls):
                desk.fileInput(phase: .dropped(urls.map { DroppedFile(url: $0) }, at: Vec2(pt.0, pt.1)), at: pt)
            case .dragFilesLeave:
                desk.fileInput(phase: .exited, at: pt)
            }
            desk.drain(desktop: desktop, t: t)
            desk.catchUp(desktop: desktop, t: t)
        }

        func makeDesktopTreeData(at t: Double) throws -> Data {
            guard let sel = desk.selectedIndex else { throw missingWindow }
            let windowsTree: [[String: Any]] = desk.members.indices.map { i in
                let st = desk.stateSnapshot(for: i)
                return [
                    "key": desk.members[i].key,
                    "frame": st.frame,
                    "visible": st.visible,
                    "focused": st.focused,
                ]
            }
            var treeObj = desk.members[sel].treeJSON(at: t)
            treeObj["windows"] = windowsTree
            applyTreeHook(&treeObj)
            return try JSONSerialization.data(withJSONObject: treeObj, options: [.sortedKeys, .prettyPrinted])
        }

        func writeDesktopTree(_ data: Data, to path: String) throws {
            let treeURL = URL(fileURLWithPath: path)
            let dir = treeURL.deletingLastPathComponent()
            if !dir.path.isEmpty {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try data.write(to: treeURL, options: .runeOutput)
        }

        var windowFrames: [HeadlessWindowFrame] = []
        var capturedSnapTreeData: Data? = nil
        var writtenTreeAtPaths: [String] = []
        for k in 0...stepCount {
            let rawT = Double(k) / fps
            let t = (k == snapFrame) ? snapTime : min(endTime, rawT)
            if k == 0 {
                // Record initial t = 0 state before firing any t = 0 script steps.
                if sortedSteps.contains(where: { $0.t <= 1e-9 }) {
                    for i in desk.members.indices {
                        windowFrames.append(desk.snapshot(for: i, t: 0.0))
                    }
                }
            }
            desk.drain(desktop: desktop, t: t)
            while stepIdx < sortedSteps.count && sortedSteps[stepIdx].t <= t + 1e-9 {
                try applyStep(sortedSteps[stepIdx], at: t)
                stepIdx += 1
                desk.drainOpened(desktop: desktop, startup: false)
            }
            if k == 1 && args.realtime {
                for m in desk.members { m.runOnReady() }
                desk.drainOpened(desktop: desktop, startup: false)
            }
            for m in desk.members where m.visible {
                m.advance(dt: 0.0)
            }
            desk.drain(desktop: desktop, t: t)
            desk.catchUp(desktop: desktop, t: t)
            for i in desk.members.indices {
                windowFrames.append(desk.snapshot(for: i, t: t))
            }
            let atSnap = (k == snapFrame)
            let extraIndices = treeFrames.filter { $0.frame == k }.map(\.index)
            if atSnap || !extraIndices.isEmpty {
                let data = try makeDesktopTreeData(at: t)
                if atSnap {
                    capturedSnapTreeData = data
                    if let base = args.treePath {
                        try writeDesktopTree(data, to: base)
                    }
                }
                if let base = args.treePath {
                    for idx in extraIndices {
                        let extraPath = treeAtPath(base, index: idx)
                        try writeDesktopTree(data, to: extraPath)
                        writtenTreeAtPaths.append(extraPath)
                    }
                }
            }
        }

        if args.windowName != nil && desk.selectedIndex == nil {
            throw missingWindow
        }
        let finalComposite = try desk.renderCompositeFrame(
            backdropRGBA: backdropRGBA,
            width: width,
            height: height
        ) { member in
            if let window = member as? any DesktopCaptureWindow {
                return try window.capture(scale: validScale, gpu: gpu)
            }
            return member.renderFrame(scale: validScale)
        }
        if let snapPath = args.snapPath {
            let snapURL = URL(fileURLWithPath: snapPath)
            try FileManager.default.createDirectory(at: snapURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try finalComposite.writePNG(to: snapURL)
        }

        let treeData: Data
        if let capturedSnapTreeData {
            treeData = capturedSnapTreeData
        } else {
            treeData = try makeDesktopTreeData(at: endTime)
            if let treePath = args.treePath {
                try writeDesktopTree(treeData, to: treePath)
            }
        }

        let run = HeadlessRun(
            scriptPath: args.scriptArg,
            events: headlessEvents,
            scale: validScale,
            fps: Float(fps),
            size: Vec2(Float(width) / validScale, Float(height) / validScale),
            start: 0.0,
            frames: stepCount + 1,
            end: endTime,
            desktopPath: args.desktopPath,
            windows: windowFrames
        )
        HeadlessRun.publish(run)

        return HeadlessRunner.Output(
            finalFrame: finalComposite,
            treeJSON: treeData,
            frameCount: stepCount + 1,
            marks: markTimes,
            windowKeys: desk.members.map(\.key),
            treeAtPaths: writtenTreeAtPaths
        )
    }
}
