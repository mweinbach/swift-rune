import RuneMotion

/// Coordinates shared by the window manager, input routing and browser compositor.
/// The canvas has one logical origin and one device scale, regardless of z-order.
internal enum InCanvas {
    static let titlebarHeight: Float = 28
    static let cornerRadius: Float = 10
    static let resizeBorder: Float = 6
    static let defaultMinContent = Vec2(180, 120)

    enum HitRegion: Equatable {
        case closeButton
        case titleBar
        case resize(ResizeEdge)
        case content

        var cursor: Cursor? {
            switch self {
            case .closeButton: .pointer
            case .titleBar: .grab
            case .resize(let edge): edge.cursor
            case .content: nil
            }
        }
    }

    enum ZBand: Int, Comparable {
        case normalWindow, alwaysOnTopWindow, overlayStatus, overlayAboveStatus, overlayAboveOverlays
        static func < (lhs: ZBand, rhs: ZBand) -> Bool { lhs.rawValue < rhs.rawValue }

        static func overlay(_ level: OverlayLevel) -> ZBand {
            switch level {
            case .status: .overlayStatus
            case .aboveStatus: .overlayAboveStatus
            case .aboveOverlays: .overlayAboveOverlays
            }
        }
    }

    struct FrameMetrics: Equatable {
        let titled: Bool
        let resizable: Bool
        static let borderless = FrameMetrics(titled: false, resizable: false)

        var titleHeight: Float { titled ? titlebarHeight : 0 }

        func outerSize(for content: Vec2) -> Vec2 {
            Vec2(dim(content.x), dim(content.y) + titleHeight)
        }

        func content(in outer: MotionRect) -> MotionRect {
            .fromXYWH(outer.x, outer.y + titleHeight, dim(outer.width), dim(outer.height - titleHeight))
        }

        func titleBar(in outer: MotionRect) -> MotionRect? {
            guard titled else { return nil }
            return .fromXYWH(outer.x, outer.y, dim(outer.width), min(titleHeight, outer.height))
        }

        func closeButton(in outer: MotionRect) -> MotionRect? {
            guard let bar = titleBar(in: outer) else { return nil }
            let side = min(18, bar.width, bar.height)
            guard side > 0 else { return nil }
            return .fromXYWH(max(bar.x, bar.right - 6 - side), bar.y + (bar.height - side) * 0.5, side, side)
        }

        func hitTest(_ point: Vec2, in outer: MotionRect) -> HitRegion? {
            guard contains(outer, point) else { return nil }
            if let close = closeButton(in: outer), contains(close, point) { return .closeButton }
            if titled && resizable {
                let border = min(resizeBorder, outer.width * 0.25, outer.height * 0.25)
                let left = point.x < outer.left + border
                let right = point.x >= outer.right - border
                let top = point.y < outer.top + border
                let bottom = point.y >= outer.bottom - border
                if top { return .resize(left ? .northWest : right ? .northEast : .north) }
                if bottom { return .resize(left ? .southWest : right ? .southEast : .south) }
                if left { return .resize(.west) }
                if right { return .resize(.east) }
            }
            if let bar = titleBar(in: outer), contains(bar, point) { return .titleBar }
            return .content
        }

        func anchored(_ frame: MotionRect, content: Vec2, anchor: ResizeAnchor) -> MotionRect {
            let size = outerSize(for: content)
            let x = anchor.pinsRight ? Float(1) : anchor.centersX ? 0.5 : 0
            return .fromXYWH(frame.x + (frame.width - size.x) * x,
                             frame.y + (frame.height - size.y) * anchor.verticalFraction, size.x, size.y)
        }

        func placement(_ outer: MotionRect, canvas: Vec2, scale: Float) -> WindowPlacement {
            let scale = Double(safeScale(scale))
            func position(_ value: Float) -> Int32 {
                guard value.isFinite else { return 0 }
                return Int32(max(Double(Int32.min), min(Double(Int32.max), (Double(value) * scale).rounded())))
            }
            func size(_ value: Float) -> UInt32 {
                UInt32(max(1, min(Double(UInt32.max), (Double(dim(value)) * scale).rounded())))
            }
            let display: ((Int32, Int32), (UInt32, UInt32)) = ((0, 0), (size(canvas.x), size(canvas.y)))
            let content = content(in: outer)
            return WindowPlacement(position: (position(outer.x), position(outer.y)),
                                   contentPosition: (position(content.x), position(content.y)),
                                   contentSize: (size(content.width), size(content.height)),
                                   scale: scale, display: display, workArea: display)
        }
    }

    static func safeScale(_ value: Float) -> Float { value.isFinite && value > 0 ? value : 1 }
    static func dim(_ value: Float) -> Float { value.isFinite ? max(1, value) : 1 }
    static func finite(_ value: Float) -> Float { value.isFinite ? value : 0 }

    static func contains(_ rect: MotionRect, _ point: Vec2) -> Bool {
        point.x.isFinite && point.y.isFinite && point.x >= rect.left && point.x < rect.right
            && point.y >= rect.top && point.y < rect.bottom
    }

    /// Keep the title bar usable when the user drags partly outside the canvas.
    /// A borderless window needs only a small reachable patch of content.
    static func clampOrigin(_ origin: Vec2, size: Vec2, canvas: Vec2, titled: Bool) -> Vec2 {
        let cw = max(0, finite(canvas.x)), ch = max(0, finite(canvas.y))
        let w = dim(size.x), h = dim(size.y)
        let keepX = min(titled ? 48 : 24, w, cw)
        let keepY = titled ? min(titlebarHeight, ch) : min(24, h, ch)
        return Vec2(max(keepX - w, min(cw - keepX, finite(origin.x))),
                    max(titled ? 0 : keepY - h, min(ch - keepY, finite(origin.y))))
    }

    static func clampContentSize(_ size: Vec2, minimum: Vec2, maximum: Vec2?, aspect: Vec2?) -> Vec2 {
        func valid(_ value: Vec2) -> Bool {
            value.x.isFinite && value.y.isFinite && value.x > 0 && value.y > 0
        }
        let cap = maximum.flatMap { valid($0) ? Vec2(dim($0.x), dim($0.y)) : nil } ?? Vec2(.infinity, .infinity)
        let floor = Vec2(min(cap.x, dim(minimum.x)), min(cap.y, dim(minimum.y)))
        var w = max(floor.x, min(cap.x, dim(size.x)))
        var h = max(floor.y, min(cap.y, dim(size.y)))
        if let aspect, valid(aspect) {
            let target = aspect.x / aspect.y
            if abs(w / h - target) > 1e-4 {
                let proposed = w / target
                h = max(floor.y, min(proposed, cap.y))
                if h != proposed { w = max(floor.x, min(cap.x, h * target)) }
            }
        }
        return Vec2(dim(w), dim(h))
    }

    static func centerOrigin(_ size: Vec2, canvas: Vec2) -> Vec2 {
        Vec2(max(0, (canvas.x - size.x) * 0.5), max(0, (canvas.y - size.y) * 0.5))
    }

    static func cascadeOrigin(_ size: Vec2, canvas: Vec2, index: Int, titled: Bool) -> Vec2 {
        let point = 32 + Float(index % 8) * 24
        let origin = Vec2(min(point, max(0, canvas.x - size.x)), min(point, max(0, canvas.y - size.y)))
        return clampOrigin(origin, size: size, canvas: canvas, titled: titled)
    }

    struct MoveConstraints {
        var canvas: Vec2
        var minimum: Vec2
        var maximum: Vec2?
        var aspect: Vec2?
        var titled: Bool
        var closeRect: MotionRect?

        func resized(_ start: MotionRect, edge: ResizeEdge, delta: Vec2) -> MotionRect {
            let title = titled ? titlebarHeight : 0
            let left = edge == .west || edge == .northWest || edge == .southWest
            let right = edge == .east || edge == .northEast || edge == .southEast
            let top = edge == .north || edge == .northWest || edge == .northEast
            let bottom = edge == .south || edge == .southWest || edge == .southEast
            let dx = finite(delta.x), dy = finite(delta.y)
            let raw = Vec2(dim(start.width) + (left ? -dx : right ? dx : 0),
                           dim(start.height - title) + (top ? -dy : bottom ? dy : 0))
            let content = clampContentSize(raw, minimum: minimum, maximum: maximum, aspect: aspect)
            let width = content.x
            var height = content.y + title
            let x = left ? start.right - width : start.x
            var y = top ? start.bottom - height : start.y
            if titled && top && y < 0 {
                y = 0
                height = title + clampContentSize(Vec2(width, dim(start.bottom - title)),
                                                  minimum: minimum, maximum: maximum, aspect: nil).y
            }
            let position = clampOrigin(Vec2(x, y), size: Vec2(width, height), canvas: canvas, titled: titled)
            return .fromXYWH(position.x, position.y, width, height)
        }
    }
}
