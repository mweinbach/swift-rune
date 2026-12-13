import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef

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
                      let x = HeadlessRunner.scriptDouble(rawFrame[0]), x.isFinite,
                      let y = HeadlessRunner.scriptDouble(rawFrame[1]), y.isFinite,
                      let w = HeadlessRunner.scriptDouble(rawFrame[2]), w.isFinite, w > 0,
                      let h = HeadlessRunner.scriptDouble(rawFrame[3]), h.isFinite, h > 0 else {
                    throw VirtualDesktopError.invalidScript("script: display \(i) needs \"frame\": [x, y, width, height]")
                }
                let dScale: Double
                if let rawScale = d["scale"] {
                    if rawScale is NSNull {
                        dScale = scale
                    } else if let n = HeadlessRunner.scriptDouble(rawScale), n.isFinite, n > 0 {
                        dScale = n
                    } else {
                        throw VirtualDesktopError.invalidScript("script: display \(i) \"scale\" must be a number above 0")
                    }
                } else {
                    dScale = scale
                }
                let id: UInt32
                if let n = d["id"] as? NSNumber, !HeadlessRunner.isJSONBool(n),
                   let raw = UInt64(n.stringValue) {
                    id = UInt32(truncatingIfNeeded: raw)
                } else {
                    id = UInt32(i + 1)
                }
                let primary = HeadlessRunner.scriptBool(d["primary"]) ?? false
                parsedDisplays.append(VirtualDisplay(id: id, frame: [x, y, w, h], scale: dScale, primary: primary))
            }
            desktop.displays = parsedDisplays
        }

        if let rawPointer = dict["pointer"] {
            guard let arr = rawPointer as? [Any], arr.count == 2,
                  let px = HeadlessRunner.scriptDouble(arr[0]), px.isFinite,
                  let py = HeadlessRunner.scriptDouble(arr[1]), py.isFinite else {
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
        // Match Rust's saturating casts even for a very large global
        // workspace. A finite JSON number may exceed a native coordinate.
        func origin(_ x: Double) -> Int32 {
            if x.isNaN { return 0 }
            return Int32(exactly: x.rounded()) ?? (x < 0 ? .min : .max)
        }
        func extent(_ x: Double) -> UInt32 {
            guard x > 0 else { return 0 }
            return UInt32(exactly: x.rounded()) ?? .max
        }
        return displays.map { d in
            DisplayInfo(
                id: .fromRaw(UInt64(d.id)),
                name: "headless",
                position: (origin(d.frame[0] * d.scale), origin(d.frame[1] * d.scale)),
                size: (extent(d.frame[2] * d.scale), extent(d.frame[3] * d.scale)),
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
        let localPointer: (Float, Float)? = pointer.flatMap { (point) in
            let px = point.0 - d.frame[0], py = point.1 - d.frame[1]
            guard px >= 0, px < d.frame[2], py >= 0, py < d.frame[3] else { return nil }
            return (Float(px), Float(py))
        }
        let local = OverlayGeometry.localRectWithPointer(
            at: OverlayGeometry.Placement(size: Vec2(size.0, size.1)),
            placement: placement,
            area: Vec2(Float(d.frame[2]), Float(d.frame[3])), pointer: localPointer
        )
        return (d.id, [Float(d.frame[0]) + local[0], Float(d.frame[1]) + local[1], local[2], local[3]])
    }

    internal func resolveDisplayIndex(target: DisplayTarget) -> Int {
        let requestedID: UInt64?
        switch target {
        case .id(let rid):
            requestedID = rid.virtualId.flatMap(UInt64.init(exactly:))
        case .native(let nid):
            requestedID = nid.virtualId.flatMap(UInt64.init(exactly:))
        case .index(let idx):
            return displays.indices.contains(idx) ? idx : 0
        case .primary, .underPointer, .named:
            requestedID = nil
        }

        let bounds = displays.map { [$0.frame[0], $0.frame[1], $0.frame[0] + $0.frame[2], $0.frame[1] + $0.frame[3]] }
        let primaryIdx = displays.firstIndex(where: \.primary)
        let requestedIdx = requestedID.flatMap { rid in displays.firstIndex(where: { UInt64($0.id) == rid }) }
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
            return Int(exactly: px)
        }
        guard let w = side(size.0), let h = side(size.1) else { return nil }
        return (w, h)
    }

    public typealias WindowLayer = (
        rgba: [UInt8], width: Int, height: Int, originPx: (Float, Float),
        cornerRadiusPx: Float, hasShadow: Bool, isKey: Bool
    )

    /// The original Swift API treats every source as linear-light.
    public static func compositeFrame(
        backdropRGBA: [UInt8],
        width: Int,
        height: Int,
        scale: Float,
        windows: [WindowLayer],
        opacities: [Float] = []
    ) -> Frame {
        compositeFrame(backdropRGBA: backdropRGBA, width: width, height: height, scale: scale,
                       windows: windows, opacities: opacities, srgbBlend: [])
    }

    /// The same sRGB-encoded RGBA8 target is read through each window's
    /// working color space. Backdrops and shadow masks always use linear light.
    public static func compositeFrame(
        backdropRGBA: [UInt8],
        width: Int,
        height: Int,
        scale: Float,
        windows: [WindowLayer],
        opacities: [Float] = [],
        srgbBlend: [Bool]
    ) -> Frame {
        guard width > 0, height > 0, width <= Int.max / 4 / height else {
            return Frame(width: 0, height: 0, rgba: [])
        }
        let count = width * height * 4
        let srgbToLin = CapturePixels.srgbDecodeTable
        var out = backdropRGBA
        if out.count > count { out.removeLast(out.count - count) }
        if out.count < count { out.append(contentsOf: repeatElement(0, count: count - out.count)) }
        for pixel in stride(from: 3, to: count, by: 4) { out[pixel] = 255 }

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

        for (index, win) in windows.enumerated() {
            let windowOpacity = opacities.indices.contains(index) ? WindowOpacity.clamp(opacities[index]) : 1
            guard windowOpacity > 0, win.width > 0, win.height > 0,
                  win.width <= win.rgba.count / 4 / win.height else { continue }
            let srgb = srgbBlend.indices.contains(index) && srgbBlend[index]
            let ww = Float(win.width)
            let wh = Float(win.height)
            let ox = win.originPx.0
            let oy = win.originPx.1
            let padding = ceil((keyShadow.sigma * scale * 3) / downF) * downF
            let hasShadow = win.hasShadow && scale > 0 && padding <= Float(maxBackdropSide)
            let margin = hasShadow ? padding + keyShadow.offset * scale : 0
            guard ox < Float(width) + margin, ox + ww > -margin,
                  oy < Float(height) + margin, oy + wh > -margin else { continue }

            if hasShadow {
                let (sigmaPt, offsetPt, opacity) = win.isKey ? keyShadow : normalShadow
                let pad = Int(padding)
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
                        // Each of the three GPU mask targets is R16Float.
                        mask0[my * maskW + mx] = BackdropPyramid.half(sum / 16.0, nearestEven: true)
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
                        mask1[row + x] = BackdropPyramid.half(sum / weightTotal, nearestEven: true)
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
                        mask0[row + x] = BackdropPyramid.half(sum / weightTotal, nearestEven: true)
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
                            let sa = max(0.0, min(1.0, mVal * opacity * windowOpacity))
                            if sa > 0.0 {
                                let dst = (y * width + x) * 4
                                let inv = 1.0 - sa
                                for channel in dst..<(dst + 3) {
                                    let value = srgbToLin[Int(out[channel])] * inv
                                    out[channel] = CapturePixels.byte(Color.extendedSrgbEncode(value))
                                }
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
                let ly = Float(y) + 0.5 - oy
                let wy = Int(floor(ly))
                guard wy >= 0 && wy < win.height else { continue }
                for x in minX...maxX {
                    let lx = Float(x) + 0.5 - ox
                    let wx = Int(floor(lx))
                    guard wx >= 0 && wx < win.width else { continue }
                    let cov = max(0, min(1, 0.5 - roundedSDF(lx, ly, ww, wh, win.cornerRadiusPx))) * windowOpacity
                    if cov <= 0.0 { continue }

                    let srcIdx = (wy * win.width + wx) * 4
                    // Both reference and GPU window captures supply straight
                    // RGBA. Associate it once, in the window's blend space.
                    let sa = (Float(win.rgba[srcIdx + 3]) / 255.0) * cov
                    if sa <= 0 { continue }
                    let dstIdx = (y * width + x) * 4
                    let inv = 1.0 - sa
                    for channel in 0..<3 {
                        let source = win.rgba[srcIdx + channel]
                        let base = out[dstIdx + channel]
                        if sa == 1 {
                            out[dstIdx + channel] = source
                        } else if srgb {
                            let value = Float(source) * sa + Float(base) * inv
                            out[dstIdx + channel] = UInt8(clamping: Int(value.rounded()))
                        } else {
                            let value = srgbToLin[Int(source)] * sa + srgbToLin[Int(base)] * inv
                            out[dstIdx + channel] = CapturePixels.byte(Color.extendedSrgbEncode(value))
                        }
                    }
                }
            }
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
        counter &+= 1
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
        }).max(by: { ($0.stamp, $0.index) < ($1.stamp, $1.index) }) {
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
    public var releaseKeys: Bool

    public init(front: Bool = false, keys: Bool = false, releaseKeys: Bool = false) {
        self.front = front
        self.keys = keys
        self.releaseKeys = releaseKeys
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
    var opacity: Float { get }
    var onTop: Bool { get }
    var zRank: Int { get }
    var canKey: Bool { get }
    func hitLocal(_ point: Vec2) -> Bool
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
    func runClipboardChangeHook()
    func runServiceHook(_ message: String, input: ServiceInput)
    func applyPreferences(_ patch: HeadlessPreferences, textScale: Float?)
    func closeRequested()
    func quitRequested() -> QuitResponse?
    func quitRequested(reason: QuitReason) -> QuitResponse?
    func isUserPresenceOpen() -> Bool
    func resolveUserPresence(_ answer: UserPresenceEvent) throws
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
    /// Working blend space of the most recently rendered window.
    var srgbBlend: Bool { get }
}

public extension DesktopMember {
    var zRank: Int { onTop ? 1 : 0 }
    var canKey: Bool { visible && !clickThrough }
    func hitLocal(_ point: Vec2) -> Bool { !clickThrough }
    var opacity: Float { 1 }
    var srgbBlend: Bool { false }
    var isFinished: Bool { false }
    func runOnReady() {}
    var hasPendingSharedWindows: Bool { false }
    func takePendingSharedWindows() -> [AnyWindowSpec] { [] }
    func resizeBy(dw: Float, dh: Float) {}
    func runPowerHook(_ event: PowerEvent) {}
    func runClipboardChangeHook() {}
    func runServiceHook(_ message: String, input: ServiceInput) {}
    func applyPreferences(_ patch: HeadlessPreferences, textScale: Float?) {}
    func closeRequested() {}
    func quitRequested() -> QuitResponse? { nil }
    func quitRequested(reason: QuitReason) -> QuitResponse? { quitRequested() }
    func isFileDialogOpen() -> Bool { false }
    func isUserPresenceOpen() -> Bool { false }
    func resolveUserPresence(_ answer: UserPresenceEvent) throws {
        throw UserPresenceError.failed("no user-presence request is open")
    }
    func resolveFileDialog(_ url: URL?) throws {}
    func resolveFileDialogFiles(_ urls: [URL]?) throws {}
}

private protocol DesktopCaptureWindow: AnyObject {
    #if canImport(Metal)
    var initialGpu: ExternalGpu? { get }
    #endif
    func collectPendingInteractions()
    var frameSink: (any FrameSink)? { get }
    var captureRenderer: OffscreenGPURenderer? { get set }
    func prepareForInput()
    func checkFrame() throws
    func trace(_ trace: ToolingTraceWriter, time: Double, cpuMs: Double)
    func capture(scale: Float, gpu: OffscreenGPURenderer?) throws -> Frame
}

/// A desktop window whose `WindowHandle` requests drain headless (`d4cf8549d`).
private protocol DesktopHandleHost: AnyObject {
    var hostHandle: WindowHandle? { get }
}

extension DesktopWindow: DesktopHandleHost {}

/// A desktop window `--script` `focus_key` can focus (`Kind::FocusKey`, `da870c76f`).
private protocol DesktopFocusKeyTarget: AnyObject {
    func scriptFocusKey(_ key: String, ring: Bool)
    func scriptAction(_ step: ScriptStep)
    func fireMenu(_ selector: String) throws
    func fireShortcut(_ chord: Chord) -> Bool
    var popupOpen: Bool { get }
    func resolvePopup(_ picked: String?) throws
}

extension DesktopWindow: DesktopFocusKeyTarget {
    fileprivate func scriptFocusKey(_ key: String, ring: Bool) {
        runtime.scriptFocusKey(key, ring: ring)
    }

    fileprivate func scriptAction(_ step: ScriptStep) {
        var pointer = ScriptPointer(resizeFrom: runtime.viewport)
        pointer.input(in: runtime, step, at: runtime.pointer() ?? .zero, scale: runtime.pixelScale)
    }

    fileprivate func fireMenu(_ selector: String) throws {
        guard let appShared else { throw MenuError.notRunning }
        try AppMenuBridge.fire(selector, for: appShared)
    }

    fileprivate func fireShortcut(_ chord: Chord) -> Bool {
        guard runtime.activeModalPath == nil, let registry = runtime.shortcutRegistry,
              registry.dispatch(.init(key: chord.key, mods: chord.mods)) != .unhandled else { return false }
        runtime.dirtyCommit(at: runtime.currentTime, why: CommitWhy.input)
        return true
    }

    fileprivate var popupOpen: Bool { runtime.popupJSON() != nil }

    fileprivate func resolvePopup(_ picked: String?) throws {
        try runtime.resolvePopup(picked)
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
private protocol DesktopToolingSession: AnyObject {
    func applyLaunchOptions(_ args: ToolingArgs, selected: Bool, applyScene: Bool) throws
}

public final class DesktopWindow<State>: DesktopMember, DesktopCaptureWindow, DesktopToolingSession {
    fileprivate func collectPendingInteractions() { runtime.interactionFlush(wait: false) }
    public let key: String
    public let runtime: Runtime<State>
    public private(set) var frame: [Float]
    public private(set) var life: DesktopWindowLife
    private var windowClickThrough: Bool
    private let overlayHost: HeadlessOverlay<State>?
    public var clickThrough: Bool { overlayHost?.clickThrough ?? windowClickThrough }
    public var zRank: Int { overlayHost?.zRank ?? (onTop ? 1 : 0) }
    public var canKey: Bool { overlayHost?.canKey ?? (visible && !clickThrough) }
    public func hitLocal(_ point: Vec2) -> Bool { overlayHost?.hitLocal(point) ?? !clickThrough }
    public var opacity: Float { overlayHost?.opacity ?? runtime.windowEffects.opacity.current }
    public var srgbBlend: Bool { runtime.srgbBlend }
    public private(set) var onTop: Bool
    public let cornerRadius: Float
    public let hasShadow: Bool
    public let keepRunning: Bool
    public let releasesGpuWhenClosed: Bool
    public let isPanel: Bool
    public let isMain: Bool
    public let position: (Int32, Int32)?
    private let physicalSize: (UInt32, UInt32)?
    private let startsCentered: Bool

    private var currentTime: Double = 0
    private var lastScene: RefScene?
    private var capturedSurfaces: Result<[RefSurfaceDraw], any Error> = .success([])
    fileprivate let frameSink: (any FrameSink)?
    #if canImport(Metal)
    fileprivate let initialGpu: ExternalGpu?
    #endif
    fileprivate weak var captureRenderer: OffscreenGPURenderer?
    private var lastProductionFrame: Result<RenderFrame, any Error>?
    private let paint: HeadlessWindowPaint<State>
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
    private var launchSpec: AppWindowSpec<State>?
    public var resizeAnchor: ResizeAnchor
    public var sizeLimits: ((Float, Float), (Float, Float)?)
    /// `Tx.setWindowAspectRatio` / `App.aspectRatio`, latched per turn (`2a85fdc73`).
    public private(set) var aspectRatio: (Float, Float)?
    private var visibleWorkArea: [Float] = [0, 0, 1920, 1080]
    private var frameMotion = HeadlessWindowFrameMotion()

    public var frameIsMoving: Bool { frameMotion.moving }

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
        self.paint = HeadlessWindowPaint(spec: spec, key: key)
        self.overlayHost = spec.headlessOverlay
        self.launchSpec = spec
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
        Credentials.noteHeadlessRuntime()
        let (rt, sceneSetup, sceneWindows) = withSceneSetupWindows {
            withSceneClock(SceneClock(now: 0, dt: 0)) {
                spec.headlessOverlay?.runtime ?? Runtime<State>(
                    state: spec.appSpec.makeState(),
                    viewport: logicalSize,
                    pixelScale: validScale,
                    systemDark: spec.appSpec.dark ?? dark,
                    waker: w,
                    onKey: spec.appSpec.onKey,
                    view: spec.appSpec.view
                )
            }
        }
        rt.headlessPoolOwnsOverlays = true
        rt.windowFocused = false
        rt.kitHooks.windowFocused = false
        rt.seedWindowAppearance(spec.colorScheme)
        rt.windowTitle = spec.appSpec.title
        rt.srgbBlend = spec.appSpec.srgbBlend
        rt.configureFamilyFeatures(spec.appSpec.familyFeatureDefaults)
        rt.setMaxNativeMaterials(spec.maxNativeMaterials)
        rt.gpuLossPolicy = spec.gpuLossPolicy
        if let strictKeys = spec.appSpec.strictKeys { rt.setStrictKeys(strictKeys) }
        rt.poll = spec.appSpec.poll
        rt.setOnClockChange(spec.appSpec.onClockChange)
        rt.prepareForHeadlessFrames()
        rt.turnHooks = spec.appSpec.turnHooks
        rt.setWindowKey(key)
        rt.onAppFileDrop = spec.appSpec.onFileDrop
        rt.onFileDrop = spec.appSpec.onFileDropPhase
        rt.fitHeight = spec.fitContentHeight
        rt.fitWindowState.anchor = spec.options.resizeAnchor
        rt.tabVisitsControls = tabVisitsControls
        // The capture presets (`RUNE_CONTRAST`, `RUNE_INCREASE_CONTRAST`) as `tooling::runtime_for` applies them (#981).
        rt.applyCapturePresets()
        spec.configureRuntime?(rt)
        rt.sharedWindowSettings = SharedWindowSettings(spec)
        rt.seedSystemChrome(spec.systemChrome)
        rt.onWindowEvent = spec.onWindowEvent
        rt.installPointerMap(spec.pointerMap)
        rt.installPopupMenus(from: spec)
        if let keymap = spec.initialKeymap { rt.setKeymap(keymap) }
        rt.onEdrHeadroom = spec.onEdrHeadroom
        // `b7c08e2ae`: a primary app with `App.sharedWindow` windows shares its state with them.
        rt.linkPrimarySharedState(owner: spec.appShared, waker: w)
        rt.mergeSceneSetup(sceneSetup)
        rt.mergeSceneWindows(sceneWindows)
        spec.appShared?.setWaker(w)
        if spec.appSpec.dark != nil {
            rt.setSystemDark(spec.appSpec.dark!)
        } else {
            rt.setSystemDark(dark)
        }
        rt.setViewport(logicalSize, pixelScale: validScale)
        rt.setHeadlessChrome(spec.chrome, titlebar: spec.titlebar,
                             borderless: spec.options.borderless || spec.chrome.borderless)
        if let onClose { rt.onClose = onClose }
        if let specReopen = spec.onReopen { rt.onReopen = specReopen }
        if let hook = spec.onClipboardChange { rt.onClipboardChange = hook }
        if let hook = spec.onFrameLanded { rt.onFrameLanded = hook }
        rt.serviceHandlers = spec.serviceHandlers
        if let onFocus { rt.onFocus = onFocus }
        self.runtime = rt
        self.appShared = spec.appShared
        if let appShared = spec.appShared {
            AppMenuBridge.attach(spec.menuItems, to: appShared, headless: true)
            self.shortcutGuard = ShortcutGuard.attach(shared: appShared, wake: w, headless: true)
        }
        self.onCloseHook = rt.onClose
        self.onCloseRequestHook = spec.onCloseRequest
        self.onQuitRequestHook = spec.effectiveOnQuitRequest
        self.onPowerHook = spec.onPower
        self.onReopenHook = rt.onReopen
        self.onReadyHook = spec.onReady
        self.frameSink = spec.appSpec.frameSink
        #if canImport(Metal)
        self.initialGpu = spec.externalGpu
        #endif
        rt.windowEffects.transparent = spec.options.transparent
        self.resizeAnchor = spec.options.resizeAnchor
        // Headless windows have no native minimum. Only application-specified
        // constraints participate in the virtual frame and content-fit math.
        self.sizeLimits = spec.options.sizeLimits(appMin: spec.appSpec.minSize.map { ($0.x, $0.y) } ?? (0, 0))
        self.aspectRatio = spec.options.aspectRatio
        self.keepRunning = spec.keepRunning
        self.releasesGpuWhenClosed = spec.releasesGpuWhenClosed && !spec.macosWindow.launcher
        self.isPanel = spec.macosWindow.nonactivatingPanel || spec.macosWindow.launcher
        self.isMain = isMain
        self.windowClickThrough = spec.options.clickThrough
        self.onTop = spec.options.alwaysOnTop
        self.hasShadow = spec.macosWindow.shadow ?? spec.options.hasShadow
        let decorated = !spec.options.borderless && !spec.options.transparent
        self.cornerRadius = spec.macosWindow.cornerRadius ?? (decorated ? 10.0 : 0.0)
        self.position = spec.options.position
        self.physicalSize = spec.options.physicalSize
        self.startsCentered = spec.isCentered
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

    public var visible: Bool { overlayHost?.drawing ?? life.isShown }

    public var isFinished: Bool { overlayHost?.finished ?? life.isFinished }

    public var hasPendingSharedWindows: Bool {
        !isFinished && (runtime.hasPendingSharedWindows || appShared?.deferredOverlays.hasPending == true)
    }

    public func takePendingSharedWindows() -> [AnyWindowSpec] {
        let overlays = appShared?.deferredOverlays.takeHeadless(OverlayDefaults(from: runtime)) ?? []
        return runtime.takePendingSharedWindows() + overlays
    }

    public func runOnReady() {
        guard let ready = onReadyHook else { return }
        onReadyHook = nil
        guard hostHandle?.isClosed != true else { return }
        ready(hostHandle ?? WindowHandle(key: key))
    }

    public var hasPending: Bool {
        if let overlayHost { return overlayHost.pending }
        return runtime.closeWindowRequested
            || runtime.userCloseRequested || runtime.quitRequested || runtime.relaunchRequested
            || hasPendingSharedWindows
            || runtime.hasPendingCommit
            || runtime.hasPendingActions
            || sharedWakeFlag.get()
            || (hostHandle?.headlessPending ?? false)
    }

    public var isStale: Bool {
        runtime.hasPendingCommit || runtime.hasPendingActions
    }

    fileprivate func applyLaunchOptions(_ args: ToolingArgs, selected: Bool, applyScene: Bool) throws {
        guard let spec = launchSpec else { return }
        if selected && args.treePath != nil { runtime.enableKeyWarnings() }
        if args.tracePath != nil && runtime.traceChannels == nil { runtime.traceChannels = [:] }
        launchSpec = nil
        let own = try spec.tryResolveArgs {
            var inherited = inheritedHeadlessArgs(args, selected: applyScene, applyScene: applyScene)
            // --size belongs to the entire desktop output. A window may still supply its own size.
            inherited.viewportOverride = nil
            return inherited
        }
        if !args.realtime { onReadyHook = nil }
        try runtime.startToolingWindow(spec, args: own, windowed: false)
        if let overlayHost {
            overlayHost.prepare(selected: applyScene && args.windowName != nil && args.sceneName != nil,
                                area: nil, wake: waker)
        }
        frame[2] = runtime.viewport.x
        frame[3] = runtime.viewport.y
    }

    public func start(desktop: VirtualDesktop) {
        if let overlayHost {
            if launchSpec != nil { overlayHost.prepare(selected: false, area: nil, wake: waker) }
            overlayHost.resolve(desktop, at: 0, scale: runtime.windowScale())
            frame = overlayHost.frame
            return
        }
        let display = desktop.displayAt(position)
        visibleWorkArea = display.frame.map(Float.init)
        // A physical size is relative to its destination display, which
        // need not use the output image's raster scale.
        let size = physicalSize.map { pixels in
            Vec2(max(1, Float(Double(pixels.0) / display.scale)),
                 max(1, Float(Double(pixels.1) / display.scale)))
        } ?? Vec2(frame[2], frame[3])
        var targetH = size.y
        if runtime.fitHeight {
            runtime.setWindowViewport(size, pixelScale: runtime.windowScale())
            let clamped = WindowFrame.clampSize((size.x, runtime.contentHeight()), min: sizeLimits.0, max: sizeLimits.1)
            targetH = clamped.1
        }
        let f = startsCentered && position == nil
            ? WindowFrame.target(current: [visibleWorkArea[0], visibleWorkArea[1], size.x, targetH],
                                 outer: nil, minOuter: sizeLimits.0, center: true,
                                 visible: visibleWorkArea, anchor: resizeAnchor)
            : desktop.openAt(position: position, size: (size.x, targetH))
        frame = f
        runtime.setWindowViewport(Vec2(f[2], f[3]), pixelScale: runtime.windowScale())
        _ = runtime.setWindowOrigin(Vec2(f[0], f[1]))
    }

    public func drain(desktop: VirtualDesktop, t: Double) -> DesktopChanges {
        defer { runtime.publishHeadlessSystemChrome(to: hostHandle) }
        currentTime = t
        if let overlayHost {
            let requests = overlayHost.drain(desktop, at: t, scale: runtime.windowScale())
            frame = overlayHost.frame
            if !overlayHost.drawing {
                runtime.cancelPopups()
                runtime.refuseFileDialog(OverlayFileDialogs.hiddenReason, at: t)
            }
            return DesktopChanges(front: requests.front, keys: requests.keys, releaseKeys: requests.releaseKeys)
        }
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
            if let (x, y) = drained.logicalPosition {
                frame[0] = Float(x)
                frame[1] = Float(y)
                _ = runtime.setWindowOrigin(Vec2(frame[0], frame[1]))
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
        // `WakeEvent::Window` / `Focus` / `Position` / `Level` queued on the handle (`d4cf8549d`).
        for request in hostHandle?.takeExtendedHeadless() ?? [] {
            switch request {
            case .setLogicalPosition(let x, let y):
                frame[0] = Float(x)
                frame[1] = Float(y)
                _ = runtime.setWindowOrigin(Vec2(frame[0], frame[1]))
            case .setResizeAnchor(let anchor):
                runtime.setFitResizeAnchor(anchor)
                resizeAnchor = anchor
            case .setSizeLimits(let limits): sizeLimits = limits.asTuple
            case .setAspectRatio(let width, let height): aspectRatio = (width, height)
            case .clearAspectRatio: aspectRatio = nil
            case .setSystemChrome(let chrome): runtime.setSystemChrome(chrome)
            case .setColorScheme(let scheme):
                runtime.setColorScheme(scheme)
            case .setWindowBackdrop(let backdrop): runtime.setWindowBackdrop(backdrop)
            case .placeDisplay(let target, let placement):
                let result = desktop.placeOverlay(requested: target, placement: placement, size: (frame[2], frame[3]))
                frame = result.frame
                runtime.setWindowViewport(Vec2(frame[2], frame[3]), pixelScale: runtime.windowScale())
                _ = runtime.setWindowOrigin(Vec2(frame[0], frame[1]))
            default: break
            }
        }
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
                let (ox, oy) = desktop.toPoints((x, y))
                frame = [ox, oy, frame[2], frame[3]]
                _ = runtime.setWindowOrigin(Vec2(ox, oy))
            case let .setOuterFrame(x, y, width, height):
                frameMotion.replace(runtime)
                let size = WindowFrame.clampSize((width, height), min: sizeLimits.0, max: sizeLimits.1)
                frame = [Float(x), Float(y), size.0, size.1]
                runtime.setWindowViewport(Vec2(size.0, size.1), pixelScale: runtime.windowScale())
                _ = runtime.setWindowOrigin(Vec2(frame[0], frame[1]))
            case .setAlwaysOnTop(let on):
                onTop = on
            case .setClickThrough(let on):
                windowClickThrough = on
            case .opacity(let request):
                runtime.windowEffects.pendingOpacity = request
            case .bindOpacity(let value):
                runtime.windowEffects.bind(value, at: t, reducedMotion: runtime.reducedMotion, painting: visible)
                hostHandle?.setOpacityState(opacity)
            case .setTransparent(let on):
                runtime.windowEffects.pendingTransparent = on
            case .setFrame(let request):
                runtime.queueWindowHandleFrame(request)
            case .center:
                runtime.queueWindowHandleFrame(WindowFrameRequest(center: true))
            case let .resize(width, height, animate):
                runtime.queueWindowHandleFrame(WindowFrameRequest(size: (width, height), animate: animate))
            default:
                break
            }
        }
        // A hook may answer a close with another request, or open a
        // dialog after the same turn has just hidden its owner.
        for _ in 0..<VirtualDesk.maxDrainPasses {
            let userClose = runtime.takeUserCloseRequest()
            let closeWindow = runtime.closeWindowRequested
            switch runtime.takeHeadlessShell() {
            case .close: close()
            case .quit, .relaunch: break
            case nil:
                if closeWindow { close() }
                else if userClose { closeRequested() }
            }
            if visible {
                runtime.openPopupHeadless()
            } else {
                runtime.cancelPopups()
                runtime.refuseFileDialog("cannot open a file dialog while the window is hidden", at: currentTime)
                runtime.refuseShare("cannot open a share sheet while the window is hidden")
                runtime.refuseUserPresence()
            }
            if !runtime.closeWindowRequested && !runtime.userCloseRequested
                && !runtime.quitRequested && !runtime.relaunchRequested { break }
        }
        return changes
    }

    public func close() {
        guard life.closes(keepRunning: keepRunning, headless: true) else { return }
        if let hook = onCloseHook {
            var tx = runtime.makeTx(at: currentTime)
            let allow = hook(&runtime.turnState, &tx)
            runtime.applyHookTx(tx, at: currentTime)
            guard allow else {
                runtime.clearShellRequests()
                return
            }
        }
        hide()
        if !keepRunning {
            life.finish()
            hostHandle?.markClosed()
            appShared?.closeHost()
            onReadyHook = nil
            shortcutGuard?.close()
            shortcutGuard = nil
            runtime.cancelPopups()
            runtime.cancelFileDialogs(at: currentTime)
            runtime.cancelShares(at: currentTime)
            runtime.cancelUserPresence()
            runtime.closeFrameCaptureHost()
            runtime.cancelAfterPresented()
            paint.close()
            runtime.unlinkSharedState()
        }
        runtime.clearShellRequests()
    }

    public func hide() {
        guard life.isShown else { return }
        life.hide()
        _ = runtime.keysLost(at: currentTime)
        runtime.cancelPopups()
        runtime.cancelFileDialogs(at: currentTime)
        runtime.cancelShares(at: currentTime)
        runtime.cancelUserPresence()
        runtime.cancelPointer(at: currentTime)
        runtime.pointerExit(at: currentTime)
        if releasesGpuWhenClosed {
            lastScene = nil
            lastProductionFrame = nil
            capturedSurfaces = .success([])
            paint.releaseHidden()
            runtime.releaseHidden()
        } else {
            runtime.dropImages()
        }
    }

    @discardableResult
    public func show() -> Bool {
        guard life.show() else { return false }
        runtime.settleReveal()
        return true
    }

    public func advance(dt: Double) { advance(dt: dt, presenting: true) }

    /// Initial layout, queued updates and newly opened windows need a tree
    /// for hit testing before the desktop presents the step.
    fileprivate func prepareForInput() { advance(dt: 0, presenting: false) }

    fileprivate func checkFrame() throws {
        if case let .failure(error)? = lastProductionFrame { throw error }
        if case let .failure(error)? = paint.pixels { throw error }
        if case let .failure(error) = capturedSurfaces { throw error }
    }

    fileprivate func trace(_ trace: ToolingTraceWriter, time: Double, cpuMs: Double) {
        trace.recordFrame(runtime: runtime, tMs: time * 1000, cpuMs: cpuMs)
    }

    private func advance(dt: Double, presenting: Bool) {
        guard !isFinished else { return }
        defer { runtime.publishHeadlessSystemChrome(to: hostHandle) }
        currentTime += dt
        overlayHost?.tick(at: currentTime)
        let elapsed = max(dt, currentTime - runtime.currentTime)
        takeDesktopFrame(at: currentTime)
        if let next = frameMotion.step(runtime, at: currentTime, scale: runtime.windowScale(), anchor: resizeAnchor) {
            frame = next
        }
        let effects = runtime.windowEffects
        effects.step(at: currentTime, handle: hostHandle, reducedMotion: runtime.reducedMotion, painting: visible)
        runtime.windowResting = !frameMotion.moving && !runtime.hasPendingWindowFrame && !effects.moving && !effects.motionPending
        runtime.applyOffscreenAppearance()
        let attempt = paint.begin(runtime, presenting: presenting && visible)
        defer { attempt?.end() }
        FrameStageEmitter.withStage(.runtime) {
            if let captureRenderer {
                lastProductionFrame = Result { try captureRenderer.frame(runtime, at: currentTime) }
                lastScene = nil
            } else {
                captureReferenceScene()
                lastProductionFrame = nil
            }
        }
        let shown = runtime.hasPendingWindowFrame && runtime.takeFitWindowHeld() ? 0.0 : elapsed
        takeDesktopFrame(at: currentTime - shown)
        guard presenting, visible else { return }
        paint.finish(attempt, runtime: runtime, key: key, at: currentTime,
                     renderer: captureRenderer, rendered: try? lastProductionFrame?.get(), scene: lastScene) {
            try self.capture(scale: self.runtime.pixelScale, gpu: self.captureRenderer)
        }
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

    private func takeDesktopFrame(at start: Double) {
        let effects = runtime.windowEffects
        if effects.pendingOpacity != nil {
            effects.latch(at: start, reducedMotion: runtime.reducedMotion, painting: visible)
            hostHandle?.setOpacityState(opacity)
        }
        if let anchor = runtime.takeResizeAnchor() { resizeAnchor = anchor }
        if let ratio = runtime.takeWindowAspectRatio() { aspectRatio = ratio }
        let desktop = HeadlessWindowFrameMotion.Desktop(
            frame: frame, visible: visibleWorkArea, anchor: resizeAnchor, aspectRatio: aspectRatio
        )
        frameMotion.take(runtime, at: start, limits: &sizeLimits, scale: runtime.windowScale(), desktop: desktop)
    }

    public func resizeBy(dw: Float, dh: Float) {
        if let overlayHost {
            overlayHost.handle.resize(Vec2(max(1, frame[2] + dw), max(1, frame[3] + dh)))
            return
        }
        frameMotion.replace(runtime)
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
        paint.reports?.host?.reportFocus(focused)
        if !focused { paint.reports?.clearInput() }
        if let overlayHost {
            overlayHost.handle.deliverNativeFocus(focused, at: currentTime)
        } else {
            runtime.windowFocus(focused, at: currentTime)
        }
    }

    public func input(_ kind: DesktopInputKind, at localPt: (Float, Float)) {
        InputTime.withVirtualInput(true) { dispatch(kind, at: localPt) }
    }

    private func dispatch(_ kind: DesktopInputKind, at localPt: (Float, Float)) {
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
            event.unroutedDy = event.unroutedDy.map { $0 / zoom }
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
            runtime.scriptPointerMotion(dx: dx, dy: dy, at: currentTime)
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
        if overlayHost != nil {
            return DesktopReopenCandidate(reopenable: false, visible: false, minimized: false,
                                          hiddenAt: nil, main: false)
        }
        return DesktopReopenCandidate(
            reopenable: !life.isFinished && !isPanel,
            visible: life.isShown,
            minimized: false,
            hiddenAt: life.hiddenAt,
            main: isMain
        )
    }

    public func runReopenHook(hasVisibleWindows: Bool) -> Bool {
        guard !life.isFinished, let hook = onReopenHook else { return false }
        var tx = runtime.makeTx(at: currentTime)
        let handled = hook(&runtime.turnState, hasVisibleWindows, &tx)
        runtime.applyHookTx(tx, at: currentTime)
        return handled
    }

    public func reopen() -> DesktopChanges {
        if overlayHost != nil { return DesktopChanges() }
        show()
        return DesktopChanges(front: true, keys: true)
    }

    public func runPowerHook(_ event: PowerEvent) {
        guard !life.isFinished, let hook = onPowerHook else { return }
        runtime.update(at: currentTime) { state, tx in hook(&state, event, &tx) }
    }

    public func runClipboardChangeHook() {
        guard !life.isFinished else { return }
        _ = runtime.dispatchClipboardChange(at: currentTime)
    }

    public func runServiceHook(_ message: String, input: ServiceInput) {
        guard !life.isFinished else { return }
        runtime.dispatchService(message, input: input, at: currentTime)
    }

    public func applyPreferences(_ patch: HeadlessPreferences, textScale: Float?) {
        guard !life.isFinished else { return }
        HeadlessLivePreferences(prefer: patch, textScale: textScale).apply(to: runtime)
    }

    public func closeRequested() {
        if overlayHost != nil { return }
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

    public func isUserPresenceOpen() -> Bool { runtime.userPresence != nil }
    public func resolveUserPresence(_ answer: UserPresenceEvent) throws {
        try runtime.resolveUserPresence(answer.result)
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
        runtime.makeEnrichedTree(realTime: t, placed: overlayHost?.placed, settle: nil, applyHook: false, headless: true)
    }

    public func renderFrame(scale: Float) -> Frame? {
        try? capture(scale: scale, gpu: captureRenderer ?? OffscreenGPURenderer.selected(for: ToolingArgs()))
    }

    fileprivate func capture(scale: Float, gpu: OffscreenGPURenderer?) throws -> Frame {
        let scaleChanged = runtime.pixelScale != scale
        if !scaleChanged, let pixels = paint.pixels { return try pixels.get() }
        // Apply presence opacity when blending, including cached and custom
        // compositor frames. A standalone capture handles its own alpha.
        return try captureUnfaded(scale: scale, gpu: gpu, scaleChanged: scaleChanged)
    }

    private func captureUnfaded(scale: Float, gpu: OffscreenGPURenderer?, scaleChanged: Bool) throws -> Frame {
        if scaleChanged {
            paint.invalidate()
            lastProductionFrame = nil
            lastScene = nil
            runtime.setViewport(runtime.viewport, pixelScale: scale)
        }
        if let gpu {
            let frame: RenderFrame
            if !scaleChanged, captureRenderer === gpu, let lastProductionFrame {
                frame = try lastProductionFrame.get()
            } else {
                frame = try gpu.frame(runtime, at: currentTime)
            }
            return try paint.render(frame, using: gpu, runtime: runtime)
        }
        if lastScene == nil || scaleChanged { captureReferenceScene() }
        guard let scene = lastScene else { throw OffscreenRenderError.capture("Missing virtual window scene") }
        return try paint.render(scene, surfaces: capturedSurfaces.get(), runtime: runtime)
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
    private var openedError: (any Error)?
    /// Take this queue at frame start so a hook that opens a child cannot
    /// make that child ready until it has also presented a frame.
    private var readyAfterFrame: [Int] = []
    private var livePreferences = HeadlessLivePreferences()

    func applyPreferences(_ patch: HeadlessLivePreferences) {
        livePreferences.merge(patch)
        for member in members where !member.isFinished {
            member.applyPreferences(patch.prefer, textScale: patch.textScale)
        }
    }
    internal var opened = HeadlessOpenedQueue()
    /// The window `--window KEY` describes; `nil` while it waits to be opened.
    internal var selectedIndex: Int? = nil
    internal weak var openedRenderer: OffscreenGPURenderer?
    internal var dark: Bool = true
    internal var standardError: FileHandle = .standardError

    public convenience init(
        members: [any DesktopMember],
        origin: (Float, Float) = (0, 0),
        scale: Float = 1.0
    ) {
        self.init(members: members, origin: origin, scale: scale, initialKey: nil)
    }

    init(members: [any DesktopMember], origin: (Float, Float), scale: Float, initialKey: Int?) {
        self.members = members
        self.zOrder = Array(members.indices)
        self.focus = DesktopFocus(keyIndex: nil, active: true)
        self.pointer = .out
        self.files = .none
        self.origin = origin
        self.scale = max(0.5, scale)
        self.zOrder.sort { members[$0].zRank < members[$1].zRank }
        if let initialKey, members.indices.contains(initialKey), canKey(initialKey) {
            bringToFront(initialKey)
            setFocus(initialKey, active: true)
        } else {
            setFocus(topmostVisible(), active: true)
        }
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
        zOrder.sort { members[$0].zRank < members[$1].zRank }
    }

    public func topmostVisible() -> Int? {
        zOrder.reversed().first { canKey($0) }
    }

    public func canKey(_ index: Int) -> Bool {
        members[index].canKey
    }

    public func apply(index: Int, changes: DesktopChanges) {
        if changes.front && members[index].visible { bringToFront(index) }
        if changes.keys && canKey(index) { setFocus(index, active: true) }
        if changes.releaseKeys && focus.keyIndex == index { setFocus(nil, active: focus.active) }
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
        guard openedError == nil, let args = openedArgs else { return }
        while hasPendingOpens() {
            var specs = opened.take()
            for m in members where !m.isFinished && m.hasPendingSharedWindows {
                specs.append(contentsOf: RuneMultiWindow.flattenWithOverlays(m.takePendingSharedWindows()))
            }
            if specs.isEmpty { break }
            for spec in specs {
                let taken = members.contains { !$0.isFinished && TextUTF8Key.equalBytes($0.key, spec.key) }
                guard spec.admitOpen(keyTaken: taken) else {
                    if let reason = spec.handle.failure() { standardError.write(Data("rune: \(reason)\n".utf8)) }
                    continue
                }
                guard spec.nativeHostEntry != nil else {
                    standardError.write(Data("rune: window \"\(spec.key)\" has no AppWindowSpec to host\n".utf8))
                    continue
                }
                let isTarget = args.windowName.map { TextUTF8Key.equalBytes($0, spec.key) } == true
                let member: any DesktopMember
                do {
                    try spec.validateQueuedHeadlessArguments()
                    member = spec.makeHostEntry().makeDesktopMember(scale: scale, dark: dark, isMain: false)
                    member.applyPreferences(args.prefer, textScale: args.textScale)
                    try (member as? any DesktopToolingSession)?.applyLaunchOptions(
                        args, selected: isTarget, applyScene: false)
                } catch {
                    spec.reject(error.localizedDescription)
                    if openedError == nil { openedError = error }
                    return
                }
                if let window = member as? any DesktopCaptureWindow {
                    window.captureRenderer = openedRenderer
                }
                member.applyPreferences(livePreferences.prefer, textScale: livePreferences.textScale)
                member.start(desktop: desktop)
                let idx = members.count
                let visible = member.visible
                members.append(member)
                if args.realtime { readyAfterFrame.append(idx) }
                zOrder.append(idx)
                zOrder.sort { members[$0].zRank < members[$1].zRank }
                if isTarget { selectedIndex = idx }
                if visible {
                    bringToFront(idx)
                    if canKey(idx) { setFocus(idx, active: true) }
                }
                if !startup {
                    prepareForInput(members[idx])
                }
            }
        }
    }

    private func prepareForInput(_ member: any DesktopMember) {
        if let window = member as? any DesktopCaptureWindow {
            window.prepareForInput()
        } else {
            member.advance(dt: 0)
        }
    }

    public func catchUp(desktop: VirtualDesktop, t: Double) {
        for _ in 0..<Self.maxDrainPasses {
            var stepped = false
            for m in members where m.visible && m.isStale {
                prepareForInput(m)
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
            return m.visible && m.opacity > 0
                && point.0 >= ox && point.1 >= oy
                && point.0 < ox + f[2] && point.1 < oy + f[3]
                && m.hitLocal(Vec2(point.0 - ox, point.1 - oy))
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
                if canKey(i) { setFocus(i, active: true) }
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
        var opacities: [Float] = []
        var srgbBlend: [Bool] = []
        var layers: [DesktopComposite.WindowLayer] = []
        for i in zOrder {
            let m = members[i]
            guard m.visible, m.opacity > 0, let frame = try capture(m) else { continue }
            opacities.append(m.opacity)
            srgbBlend.append(m.srgbBlend)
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
            windows: layers, opacities: opacities, srgbBlend: srgbBlend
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
        try runHeadlessDesktop(args: args, options: options, desktop: desktop,
                               backdropRGBA: backdropRGBA, width: width, height: height) { members }
    }

    /// Publish the resolved simulation before constructing a window. A factory
    /// can inspect its own range, scale and placement and enqueue child windows.
    static func runHeadlessDesktop(
        args: ToolingArgs,
        options: RunOptions,
        desktop: VirtualDesktop,
        backdropRGBA: [UInt8],
        width: Int,
        height: Int,
        makeMembers: () -> [any DesktopMember]
    ) throws -> HeadlessRunner.Output {
        try InputTime.withVirtualInput(true) {
            try runDesktopFrames(args: args, options: options, desktop: desktop,
                                 backdropRGBA: backdropRGBA, width: width, height: height, makeMembers: makeMembers)
        }
    }

    private static func runDesktopFrames(
        args: ToolingArgs,
        options: RunOptions,
        desktop: VirtualDesktop,
        backdropRGBA: [UInt8],
        width: Int,
        height: Int,
        makeMembers: () -> [any DesktopMember]
    ) throws -> HeadlessRunner.Output {
        let openedGuard = HeadlessOpenedGuard()
        defer { withExtendedLifetime(openedGuard) {} }
        let validScale = max(0.5, args.pixelScale)
        _ = try HeadlessRunner.cropsPx(args.cropRects, scale: validScale, frameWidth: width, frameHeight: height)
        let sortedSteps = try HeadlessWindows.scriptSteps(args).sorted { $0.t < $1.t }
        let timeline = try HeadlessTimeline.forRunner(args, steps: sortedSteps)
        var firstPixels = HeadlessFirstPixels()
        try args.validateVideoOutput()
        let viewport = args.viewportOverride ?? Vec2(Float(width) / validScale, Float(height) / validScale)
        let run = timeline.report(args, steps: sortedSteps, scale: validScale, size: viewport)
        HeadlessRun.publish(run)
        let members = makeMembers()
        // `selected` is `nil` while `--window KEY` waits for `RuneMultiWindow.openWindow` (`d4cf8549d`).
        let initialSelected: Int?
        if let key = args.windowName {
            initialSelected = members.firstIndex(where: { TextUTF8Key.equalBytes($0.key, key) })
        } else if !members.isEmpty {
            initialSelected = 0
        } else {
            throw ToolingError.invalidArgument("the app created no windows")
        }
        let missingWindow = MultiWindowError.unknownWindow(key: args.windowName ?? "", available: members.map(\.key))
        let sceneIndex = initialSelected.flatMap { index -> Int? in
            if let handle = (members[index] as? any DesktopHandleHost)?.hostHandle,
               SharedStateRegistry.isShared(handle) { return 0 }
            return index
        } ?? 0
        for (index, m) in members.enumerated() {
            // Apply the launch defaults first. The window may override individual
            // fields, and only subsequent script changes should override those.
            m.applyPreferences(args.prefer, textScale: args.textScale)
            // A dynamic target can be opened by a scene on the primary.
            // Apply that scene once, before draining the newly opened specs.
            try (m as? any DesktopToolingSession)?.applyLaunchOptions(
                args, selected: initialSelected == index, applyScene: sceneIndex == index)
            m.start(desktop: desktop)
        }
        firstPixels.stateReady()
        let originPt = (Float(desktop.primaryDisplay.frame[0]), Float(desktop.primaryDisplay.frame[1]))
        let desk = VirtualDesk(members: members, origin: originPt, scale: validScale,
                               initialKey: args.windowName == nil ? nil : initialSelected)
        defer {
            for member in desk.members {
                guard let window = member as? any DesktopCaptureWindow else { continue }
                window.collectPendingInteractions()
                window.captureRenderer = nil
            }
            InteractionOutbox.flush()
        }
        desk.selectedIndex = initialSelected
        desk.openedArgs = args
        if args.realtime { desk.readyAfterFrame = Array(desk.members.indices) }
        desk.dark = args.darkOverride ?? true
        desk.drainOpened(desktop: desktop, startup: true)
        if let error = desk.openedError { throw error }
        // A scene may have opened the target. Resolve its device and frame
        // sink after startup members have joined the desktop.
        let captureWindows = desk.members.compactMap { $0 as? any DesktopCaptureWindow }
        firstPixels.preparingGPU()
        #if canImport(Metal)
        let initialGpu = desk.selectedIndex.flatMap { (desk.members[$0] as? any DesktopCaptureWindow)?.initialGpu }
            ?? captureWindows.lazy.compactMap(\.initialGpu).first
        let gpu = try HeadlessExternalGpu.$current.withValue(initialGpu ?? HeadlessExternalGpu.current) {
            try OffscreenGPURenderer.selected(for: args)
        }
        #else
        let gpu = try OffscreenGPURenderer.selected(for: args)
        #endif
        firstPixels.gpuReady()
        desk.openedRenderer = gpu
        for member in captureWindows { member.captureRenderer = gpu }
        if args.windowName != nil, let index = desk.selectedIndex, desk.canKey(index) {
            desk.bringToFront(index)
            desk.setFocus(index, active: true)
        }

        let treeFrames = timeline.treeFrames
        let sink = desk.selectedIndex.flatMap { (desk.members[$0] as? any DesktopCaptureWindow)?.frameSink }
            ?? captureWindows.lazy.compactMap(\.frameSink).first
        var outputArgs = args
        outputArgs.pixelScale = validScale
        let outputs = try HeadlessOutputs(args: outputArgs, viewport: nil, sink: sink)
        var clip = HeadlessClip()
        let overlay = HeadlessInputOverlay()
        firstPixels.runtimeReady()
        let startFrame = timeline.startFrame
        let dumpDir = args.outDir ?? args.framesDir
        let frames = timeline.frames
        if let dumpDir { try FileManager.default.createDirectory(atPath: dumpDir, withIntermediateDirectories: true) }
        let snapFrame = timeline.snapFrame
        let stepCount = timeline.lastFrame
        let endTime = Double(stepCount) * timeline.dt

        // Only an actionable event at t = 0 requires layout before the
        // first step. Marking time and selecting a window do not draw it.
        let firstAction = sortedSteps.first { step in
            switch step.action {
            case .mark, .selectWindow: false
            default: true
            }
        }
        if let firstAction, firstAction.t <= 1e-9 {
            desk.drain(desktop: desktop, t: 0.0)
            for m in desk.members { desk.prepareForInput(m) }
            desk.drain(desktop: desktop, t: 0.0)
            if let error = desk.openedError { throw error }
        }

        var stepIdx = 0
        var lastDown: (Float, Float) = (0, 0)
        var dragTarget: (Float, Float)? = nil
        var resizeOrigins: [Int: Vec2] = [:]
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
                guard let idx = desk.members.lastIndex(where: { !$0.isFinished && TextUTF8Key.equalBytes($0.key, key) }) else {
                    throw ToolingError.invalidArgument("script: no open window with key \"\(key)\"")
                }
                if desk.members[idx].visible { desk.bringToFront(idx) }
                if desk.canKey(idx) { desk.setFocus(idx, active: true) }
                desk.drain(desktop: desktop, t: t)
                return
            }
            if case .down = step.action { dragTarget = nil }
            let pt = try resolvePoint(step)
            overlay.note(step, point: Vec2(pt.0, pt.1), time: t)
            func targets() -> [any DesktopFocusKeyTarget] {
                let key = desk.focus.keyIndex
                let order = [key].compactMap { $0 } + desk.zOrder.reversed().filter { $0 != key }
                return order.compactMap { desk.members[$0] as? any DesktopFocusKeyTarget }
            }
            switch step.action {
            case .move:
                desk.pointerInput(kind: .move, at: pt)
            case .pointerLeave:
                if let index = desk.pointer.windowIndex { desk.members[index].leave() }
                if case .over = desk.pointer { desk.pointer = .out }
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
            case .keyDown(let ev):
                if let k = desk.focus.focusedIndex {
                    desk.members[k].input(.keyDown(ev), at: (0, 0))
                }
            case let .focusKey(key, ring):
                // While another app is active, as after a click on the backdrop, keys go to it (`da870c76f`).
                if let k = desk.focus.focusedIndex, let target = desk.members[k] as? any DesktopFocusKeyTarget {
                    target.scriptFocusKey(key, ring: ring)
                }
            case .keyRepeat, .keyUp, .physical, .physicalKey, .paste, .ime:
                if let k = desk.focus.focusedIndex, let target = desk.members[k] as? any DesktopFocusKeyTarget {
                    target.scriptAction(step)
                }
            case .menu(let item):
                try fireScriptMenu(item, through: targets().map { $0.fireMenu })
            case .shortcut(let chord):
                if !targets().contains(where: { $0.fireShortcut(chord) }) {
                    throw ToolingError.invalidArgument("script shortcut: shortcut not found")
                }
            case .popupPick(let picked):
                let windows = targets()
                guard let owner = windows.first(where: { $0.popupOpen }) ?? windows.first else {
                    throw ToolingError.invalidArgument("script popup: no open popup in any window")
                }
                try owner.resolvePopup(picked)
            case .resize, .resizeDelta:
                let i = desk.focus.keyIndex ?? selectedIndex
                guard desk.members.indices.contains(i) else { break }
                let member = desk.members[i]
                let now = Vec2(member.frame[2], member.frame[3])
                let size: Vec2
                if case .resize(let absolute) = step.action {
                    size = absolute
                    resizeOrigins[i] = size
                } else if case let .resizeDelta(dw, dh) = step.action {
                    if dw == 0 && dh == 0 { resizeOrigins[i] = now }
                    let origin = resizeOrigins[i] ?? now
                    size = Vec2(origin.x + dw, origin.y + dh)
                } else { break }
                member.resizeBy(dw: size.x - now.x, dh: size.y - now.y)
            case .openUrl:
                throw ToolingError.invalidArgument("script open_url: a link opens in a single window's run (`--script` without a desktop)")
            case .mark, .awaitKey, .selectWindow:
                break
            case .windowFocus(let focused):
                desk.setActive(focused)
            case .reopen:
                desk.reopen(accessory: options.accessory, desktop: desktop, t: t)
            case .clipboardChange:
                for member in desk.members { member.runClipboardChangeHook() }
            case .service:
                throw ToolingError.invalidArgument("script service: service events run in a single window's run (`--script` without a desktop)")
            case .prefer(let patch):
                desk.applyPreferences(.init(prefer: patch))
            case .textScale(let scale):
                desk.applyPreferences(.init(textScale: scale))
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
            case .share:
                throw ToolingError.invalidArgument("script share: share events run in a single window's run (`--script` without a desktop)")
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
            case .userPresence(let answer):
                let open = ([desk.focus.keyIndex].compactMap { $0 } + desk.zOrder.reversed())
                    .first { desk.members[$0].isUserPresenceOpen() }
                let idx = open ?? desk.focus.keyIndex ?? selectedIndex
                guard desk.members.indices.contains(idx) else {
                    throw UserPresenceError.failed("no user-presence request is open")
                }
                try desk.members[idx].resolveUserPresence(answer)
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

        func composite() throws -> Frame {
            try desk.renderCompositeFrame(
                backdropRGBA: backdropRGBA,
                width: width,
                height: height
            ) { member in
                if let window = member as? any DesktopCaptureWindow {
                    return try window.capture(scale: validScale, gpu: gpu)
                }
                return member.renderFrame(scale: validScale)
            }
        }

        var snapComposite: Frame?
        var capturedSnapTreeData: Data? = nil
        var writtenTreeAtPaths: [String] = []
        var recorded: [HeadlessWindowFrame] = []
        func recordChanges(at time: Double) {
            for i in desk.members.indices {
                let next = desk.snapshot(for: i, t: time)
                if recorded.indices.contains(i) {
                    let old = recorded[i]
                    if next.frame == old.frame && next.visible == old.visible && next.focused == old.focused { continue }
                    recorded[i] = next
                } else {
                    recorded.append(next)
                }
                run.appendWindowFrame(next)
            }
        }
        for k in 0...stepCount {
            let frameStart = RuneExecutionContext.hostUptime
            let t = Double(k) * timeline.dt
            let ready = k == 0 ? [] : desk.readyAfterFrame
            if k != 0 { desk.readyAfterFrame.removeAll() }
            if k == 0 {
                // Record initial t = 0 state before firing any t = 0 script steps.
                if sortedSteps.contains(where: { $0.t <= 1e-9 }) {
                    recordChanges(at: 0)
                }
            }
            desk.drain(desktop: desktop, t: t)
            if let error = desk.openedError { throw error }
            while stepIdx < sortedSteps.count && sortedSteps[stepIdx].t <= t + 1e-9 {
                try applyStep(sortedSteps[stepIdx], at: t)
                stepIdx += 1
                desk.drainOpened(desktop: desktop, startup: false)
                if let error = desk.openedError { throw error }
            }
            if !ready.isEmpty {
                for i in ready where !desk.members[i].isFinished { desk.members[i].runOnReady() }
                desk.drain(desktop: desktop, t: t)
                if let error = desk.openedError { throw error }
            }
            for m in desk.members where !m.isFinished {
                m.advance(dt: 0.0)
                if m.visible { try (m as? any DesktopCaptureWindow)?.checkFrame() }
            }
            desk.drain(desktop: desktop, t: t)
            desk.catchUp(desktop: desktop, t: t)
            if let error = desk.openedError { throw error }
            recordChanges(at: t)
            let dark = desk.focus.focusedIndex.flatMap { desk.members[$0].backdropDark() } ?? desk.dark
            overlay.advance(viewport: viewport, args: outputArgs, at: t, dark: dark, srgbBlend: false)
            let atSnap = (k == snapFrame)
            let index = k - startFrame
            let inRange = index >= 0 && index < frames
            if let selected = desk.selectedIndex, let window = desk.members[selected] as? any DesktopCaptureWindow {
                if outputs.frameWriter == nil { outputs.frameWriter = window.frameSink.map(HeadlessFrameWriter.init) }
                let bounds = desk.members[selected].frame
                try outputs.bindTrace(Vec2(bounds[2], bounds[3]))
                if let trace = outputs.trace {
                    window.trace(trace, time: t, cpuMs: (RuneExecutionContext.hostUptime - frameStart) * 1000)
                }
            }
            let sample = index.isMultiple(of: max(1, args.stripEvery ?? 1))
            let deliver = inRange && (outputs.frameWriter != nil || args.videoPath != nil ||
                (sample && (dumpDir != nil || args.stripPath != nil)))
            let first = k == 0 && args.firstPixels
            if atSnap || deliver || first {
                let before = RuneExecutionContext.hostUptime
                let compositeFrame = try composite()
                if first {
                    firstPixels.report(bytes: compositeFrame.rgba.count, frameCpuMs: (before - frameStart) * 1000,
                                       readbackStarted: before)
                }
                let frame = try overlay.paint(compositeFrame)
                if atSnap { snapComposite = frame }
                if deliver {
                    try outputs.deliver(frame, clip: &clip, index: index, time: t, sample: sample)
                }
            }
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
        try outputs.finish()
        let finalComposite = try snapComposite ?? composite()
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

        return HeadlessRunner.Output(
            finalFrame: finalComposite,
            treeJSON: treeData,
            frameCount: stepCount + 1,
            marks: timeline.marks,
            windowKeys: desk.members.map(\.key),
            tracePath: args.tracePath,
            videoPath: args.videoPath,
            treeAtPaths: writtenTreeAtPaths
        )
    }
}
