#if !RuneKitCoreOnly || RuneKitMediaViewer
import Foundation
import Rune

public let DEFAULT_MIN_ZOOM: Float = 1
public let DEFAULT_MAX_ZOOM: Float = 16
public let DEFAULT_TWO_UP_GAP: Float = 8
public let DEFAULT_WIPE_POSITION: Float = 0.5
public let DEFAULT_WIPE_HIT_SLOP: Float = 10
public let DEFAULT_STROKE_WIDTH: Float = 0.005
public let DEFAULT_ERASER_RADIUS: Float = 0.025
public let DEFAULT_GHOST_MAX_OPACITY: Float = 0.55
public let DEFAULT_GHOST_MIN_OPACITY: Float = 0.15

/// Source aspect ratio, independent of the host window or playback resolution.
public struct AspectRatio: Equatable, Sendable {
    public let width: Float
    public let height: Float
    public var ratio: Float { width / height }

    public init(_ width: Float, _ height: Float) {
        let ratio = width / height
        let valid = width > 0 && height > 0 && ratio.isFinite && ratio > 0
        self.width = valid ? width : 16
        self.height = valid ? height : 9
    }

    public static func fromDimensions(_ width: UInt32, _ height: UInt32) -> Self {
        Self(Float(width), Float(height))
    }

    public static let hd16x9 = AspectRatio(16, 9)
    public static let scope = AspectRatio(2.39, 1)
    public static let dciFlat = AspectRatio(1.85, 1)
    public static let academy = AspectRatio(4, 3)
    public static let square = AspectRatio(1, 1)
    public static let vertical = AspectRatio(9, 16)
}

public struct MediaRect: Equatable, Sendable {
    public let x: Float
    public let y: Float
    public let width: Float
    public let height: Float
    public var right: Float { x + width }
    public var bottom: Float { y + height }
    public var center: Vec2 { Vec2(x + width / 2, y + height / 2) }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public init(_ x: Float, _ y: Float, _ width: Float, _ height: Float) {
        self.x = x.isFinite ? x : 0
        self.y = y.isFinite ? y : 0
        self.width = width.isFinite ? max(0, width) : 0
        self.height = height.isFinite ? max(0, height) : 0
    }

    public static func fromSize(_ size: Vec2) -> Self { Self(0, 0, size.x, size.y) }
    public func toArray() -> [Float] { [x, y, width, height] }

    public func contains(_ p: Vec2) -> Bool {
        p.x.isFinite && p.y.isFinite && p.x >= x && p.x <= right && p.y >= y && p.y <= bottom
    }
}

public enum MediaSlot: Sendable, Equatable { case primary, secondary, shared }
public enum ViewerMode: Sendable, Equatable { case single, twoUp, splitWipe }
public enum WipeOrientation: Sendable, Equatable { case vertical, horizontal }

public struct NormPoint: Sendable, Equatable {
    public let x: Float
    public let y: Float
    public let pressure: Float
    public var xy: Vec2 { Vec2(x, y) }

    public static func withPressure(_ x: Float, _ y: Float, _ pressure: Float) -> Self {
        Self(x, y, pressure: pressure)
    }

    public init(_ x: Float, _ y: Float, pressure: Float = 1) {
        self.x = x.isFinite ? min(1, max(x, 0)) : 0
        self.y = y.isFinite ? min(1, max(y, 0)) : 0
        self.pressure = pressure.isFinite ? min(1, max(pressure, 0)) : 1
    }
}

public func mediaToExportPx(_ point: NormPoint, size: Vec2) -> Vec2 {
    Vec2(point.x * size.x, point.y * size.y)
}

public func exportPxToMedia(_ point: Vec2, size: Vec2) -> NormPoint {
    guard size.x > 0, size.y > 0 else { return NormPoint(0, 0) }
    return NormPoint(point.x / size.x, point.y / size.y)
}

public func fitAspectRect(_ container: MediaRect, aspect: AspectRatio) -> MediaRect {
    guard !container.isEmpty else { return MediaRect(container.x, container.y, 0, 0) }
    let cw = Double(container.width), ch = Double(container.height)
    let ratio = Double(aspect.ratio)
    let width = min(cw, ch * ratio)
    let height = min(ch, cw / ratio)
    // Keep the exact origin for dimensions that round to the full extent.
    let x = Float(width) == container.width ? container.x : Float(Double(container.x) + (cw - width) * 0.5)
    let y = Float(height) == container.height ? container.y : Float(Double(container.y) + (ch - height) * 0.5)
    return MediaRect(x, y, Float(width), Float(height))
}

public func letterboxBars(_ container: MediaRect, fitted: MediaRect) -> [MediaRect] {
    var bars: [MediaRect] = []
    let left = fitted.x - container.x, right = container.right - fitted.right
    let top = fitted.y - container.y, bottom = container.bottom - fitted.bottom
    if left > 0.01 { bars.append(MediaRect(container.x, container.y, left, container.height)) }
    if right > 0.01 { bars.append(MediaRect(fitted.right, container.y, right, container.height)) }
    if top > 0.01 { bars.append(MediaRect(container.x, container.y, container.width, top)) }
    if bottom > 0.01 { bars.append(MediaRect(container.x, fitted.bottom, container.width, bottom)) }
    return bars
}

public func maxCameraPan(_ zoom: Float) -> Float {
    zoom.isFinite && zoom > 1 ? 0.5 * (1 - 1 / zoom) : 0
}

private func mediaZoomRange(_ minimum: Float, _ maximum: Float) -> ClosedRange<Float> {
    let low = minimum.isFinite && minimum >= 1 ? minimum : DEFAULT_MIN_ZOOM
    let high = maximum.isFinite && maximum >= low ? maximum : max(low, DEFAULT_MAX_ZOOM)
    return low...high
}

public func clampCamera(
    _ camera: ViewerCamera, minZoom: Float = DEFAULT_MIN_ZOOM, maxZoom: Float = DEFAULT_MAX_ZOOM
) -> ViewerCamera {
    let range = mediaZoomRange(minZoom, maxZoom)
    return ViewerCamera(zoom: min(range.upperBound, max(range.lowerBound, camera.zoom)), pan: camera.pan)
}

public func displayedMediaRect(_ stage: MediaRect, camera: ViewerCamera) -> MediaRect {
    let origin = camera.mediaToScreen(.zero, stage: stage)
    return MediaRect(origin.x, origin.y, stage.width * camera.zoom, stage.height * camera.zoom)
}

public func screenToMedia(_ point: Vec2, stage: MediaRect, camera: ViewerCamera) -> Vec2 {
    camera.screenToMedia(point, stage: stage)
}

public func screenToMediaClamped(
    _ point: Vec2, stage: MediaRect, camera: ViewerCamera, pressure: Float = 1
) -> NormPoint {
    let uv = screenToMedia(point, stage: stage, camera: camera)
    return NormPoint(uv.x, uv.y, pressure: pressure)
}

public func mediaToScreen(_ point: Vec2, stage: MediaRect, camera: ViewerCamera) -> Vec2 {
    camera.mediaToScreen(point, stage: stage)
}

public func zoomCameraAt(
    _ camera: ViewerCamera, nextZoom: Float, screenAnchor: Vec2, stage: MediaRect,
    minZoom: Float = DEFAULT_MIN_ZOOM, maxZoom: Float = DEFAULT_MAX_ZOOM
) -> ViewerCamera {
    let range = mediaZoomRange(minZoom, maxZoom)
    let zoom = min(range.upperBound, max(range.lowerBound, nextZoom.isFinite ? nextZoom : camera.zoom))
    guard !stage.isEmpty else { return ViewerCamera(zoom: zoom, pan: camera.pan) }
    let uv = camera.screenToMedia(screenAnchor, stage: stage)
    func axis(_ coord: Float, _ anchor: Float, _ origin: Float, _ size: Float) -> Float {
        let unit = (Double(anchor) - Double(origin)) / Double(size) - 0.5
        return Float(Double(coord) - 0.5 - unit / Double(zoom))
    }
    return ViewerCamera(zoom: zoom, pan: Vec2(
        axis(uv.x, screenAnchor.x, stage.x, stage.width),
        axis(uv.y, screenAnchor.y, stage.y, stage.height)))
}

public func panCameraBy(
    _ camera: ViewerCamera, deltaPx: Vec2, stage: MediaRect,
    minZoom: Float = DEFAULT_MIN_ZOOM, maxZoom: Float = DEFAULT_MAX_ZOOM
) -> ViewerCamera {
    let cam = clampCamera(camera, minZoom: minZoom, maxZoom: maxZoom)
    guard !stage.isEmpty, cam.zoom > 1 else { return cam }
    let dx = Float(Double(deltaPx.x) / (Double(cam.zoom) * Double(stage.width)))
    let dy = Float(Double(deltaPx.y) / (Double(cam.zoom) * Double(stage.height)))
    return ViewerCamera(zoom: cam.zoom, pan: Vec2(cam.pan.x - dx, cam.pan.y - dy))
}

/// Shared camera for both panes. Pan is a normalized offset from the source center.
public struct ViewerCamera: Equatable, Sendable {
    public let zoom: Float
    public let pan: Vec2
    public static let fit = ViewerCamera()

    public init(zoom: Float = 1, pan: Vec2 = .zero) {
        self.zoom = zoom.isFinite ? max(1, zoom) : 1
        let limit = maxCameraPan(self.zoom)
        self.pan = Vec2(pan.x.isFinite ? min(limit, max(-limit, pan.x)) : 0,
                        pan.y.isFinite ? min(limit, max(-limit, pan.y)) : 0)
    }

    public func zoomed(to scale: Float, at point: Vec2, stage: MediaRect) -> Self {
        guard !stage.isEmpty, scale.isFinite else { return self }
        return zoomCameraAt(self, nextZoom: scale, screenAnchor: point, stage: stage, maxZoom: .greatestFiniteMagnitude)
    }

    public func panned(by delta: Vec2, stage: MediaRect) -> Self {
        panCameraBy(self, deltaPx: delta, stage: stage, maxZoom: .greatestFiniteMagnitude)
    }

    public func screenToMedia(_ point: Vec2, stage: MediaRect) -> Vec2 {
        guard !stage.isEmpty else { return .zero }
        func axis(_ p: Float, _ origin: Float, _ length: Float, _ delta: Float) -> Float {
            Float(0.5 + Double(delta) + ((Double(p) - Double(origin)) / Double(length) - 0.5) / Double(zoom))
        }
        return Vec2(axis(point.x, stage.x, stage.width, pan.x), axis(point.y, stage.y, stage.height, pan.y))
    }

    public func mediaToScreen(_ point: Vec2, stage: MediaRect) -> Vec2 {
        guard !stage.isEmpty else { return Vec2(stage.x, stage.y) }
        func axis(_ p: Float, _ origin: Float, _ length: Float, _ delta: Float) -> Float {
            Float(Double(origin) + Double(length) * (0.5 + (Double(p) - 0.5 - Double(delta)) * Double(zoom)))
        }
        return Vec2(axis(point.x, stage.x, stage.width, pan.x), axis(point.y, stage.y, stage.height, pan.y))
    }
}

public struct PaneLayout: Sendable, Equatable {
    public let slot: MediaSlot
    public let outer: MediaRect
    public let stage: MediaRect
    public let media: MediaRect
    public var clip: MediaRect

    public init(slot: MediaSlot, outer: MediaRect, stage: MediaRect, media: MediaRect, clip: MediaRect) {
        self.slot = slot
        self.outer = outer
        self.stage = stage
        self.media = media
        self.clip = clip
    }

    fileprivate init(_ slot: MediaSlot, outer: MediaRect, aspect: AspectRatio, camera: ViewerCamera) {
        self.slot = slot
        self.outer = outer
        stage = fitAspectRect(outer, aspect: aspect)
        clip = stage
        media = displayedMediaRect(stage, camera: camera)
    }
}

public struct ViewerLayout: Equatable, Sendable {
    public let viewport: Vec2
    public let mode: ViewerMode
    public let primary: PaneLayout
    public let secondary: PaneLayout?
    public let wipeHandle: Vec2?

    public var wipeDivider: (start: Vec2, end: Vec2)? {
        guard let handle = wipeHandle else { return nil }
        let stage = primary.stage
        if primary.clip.height == stage.height && secondary?.clip.height == stage.height {
            return (Vec2(handle.x, stage.y), Vec2(handle.x, stage.bottom))
        }
        return (Vec2(stage.x, handle.y), Vec2(stage.right, handle.y))
    }

    public func pane(at point: Vec2) -> PaneLayout? {
        if mode == .twoUp, let secondary, secondary.stage.contains(point) || secondary.outer.contains(point) {
            return secondary
        }
        return primary.stage.contains(point) || primary.outer.contains(point) ? primary : nil
    }

    public func hitTestWipeHandle(_ point: Vec2, hitSlop: Float = DEFAULT_WIPE_HIT_SLOP) -> Bool {
        guard mode == .splitWipe, point.x.isFinite, point.y.isFinite, let divider = wipeDivider else { return false }
        let delta = Vec2(divider.end.x - divider.start.x, divider.end.y - divider.start.y)
        let length2 = delta.x * delta.x + delta.y * delta.y
        guard length2 > 1e-6 else { return false }
        let relative = Vec2(point.x - divider.start.x, point.y - divider.start.y)
        let projection = (relative.x * delta.x + relative.y * delta.y) / length2
        let t = min(1, max(0, projection))
        let distance = Vec2(relative.x - delta.x * t, relative.y - delta.y * t)
        let slop = hitSlop.isFinite ? max(2, hitSlop) : DEFAULT_WIPE_HIT_SLOP
        return distance.x * distance.x + distance.y * distance.y <= slop * slop
    }
}

public func hitTestWipeHandle(_ point: Vec2, layout: ViewerLayout, hitSlop: Float = DEFAULT_WIPE_HIT_SLOP) -> Bool {
    layout.hitTestWipeHandle(point, hitSlop: hitSlop)
}

public func paneAtPoint(_ point: Vec2, layout: ViewerLayout) -> PaneLayout? {
    layout.pane(at: point)
}

public func screenToWipePosition(_ point: Vec2, stage: MediaRect, orientation: WipeOrientation) -> Float {
    let vertical = orientation == .vertical
    let coordinate = vertical ? point.x : point.y
    let length = vertical ? stage.width : stage.height
    guard coordinate.isFinite, length > 0 else { return DEFAULT_WIPE_POSITION }
    return min(1, max(0, (coordinate - (vertical ? stage.x : stage.y)) / length))
}

public func computeViewerLayout(
    viewport: Vec2, aspect: AspectRatio = .hd16x9, mode: ViewerMode = .single, camera: ViewerCamera = .fit,
    wipePosition: Float = 0.5, wipeOrientation: WipeOrientation = .vertical, twoUpGap: Float = 8
) -> ViewerLayout {
    let full = MediaRect(0, 0, viewport.x, viewport.y)
    let size = Vec2(full.width, full.height)
    if mode == .twoUp {
        let gap = twoUpGap.isFinite ? min(full.width * 0.25, max(0, twoUpGap)) : 0
        let width = (full.width - gap) / 2
        let left = MediaRect(0, 0, width, full.height)
        let right = MediaRect(width + gap, 0, width, full.height)
        return ViewerLayout(viewport: size, mode: mode,
            primary: PaneLayout(.primary, outer: left, aspect: aspect, camera: camera),
            secondary: PaneLayout(.secondary, outer: right, aspect: aspect, camera: camera), wipeHandle: nil)
    }
    var primary = PaneLayout(.primary, outer: full, aspect: aspect, camera: camera)
    guard mode == .splitWipe else {
        return ViewerLayout(viewport: size, mode: mode, primary: primary, secondary: nil, wipeHandle: nil)
    }
    var secondary = PaneLayout(.secondary, outer: full, aspect: aspect, camera: camera)
    let stage = primary.stage
    let t = wipePosition.isFinite ? min(1, max(0, wipePosition)) : 0.5
    let handle: Vec2
    if wipeOrientation == .vertical {
        let width = stage.width * t
        primary.clip = MediaRect(stage.x, stage.y, width, stage.height)
        secondary.clip = MediaRect(stage.x + width, stage.y, stage.width - width, stage.height)
        handle = Vec2(stage.x + width, stage.center.y)
    } else {
        let height = stage.height * t
        primary.clip = MediaRect(stage.x, stage.y, stage.width, height)
        secondary.clip = MediaRect(stage.x, stage.y + height, stage.width, stage.height - height)
        handle = Vec2(stage.center.x, stage.y + height)
    }
    return ViewerLayout(viewport: size, mode: mode, primary: primary, secondary: secondary, wipeHandle: handle)
}
#endif
