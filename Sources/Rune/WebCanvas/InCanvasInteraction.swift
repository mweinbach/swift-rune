import RuneMotion

extension InCanvas {
    enum InteractionEvent {
        case pointerDown(slot: Int, hit: HitRegion, position: Vec2, frame: MotionRect)
        case pointerMove(position: Vec2, constraints: MoveConstraints)
        case pointerUp(position: Vec2, closeRect: MotionRect?)
        case cancel
        case windowRemoved(Int)
    }

    enum InteractionEffect: Equatable {
        case focus(Int)
        case setFrame(Int, MotionRect)
        case requestClose(Int)
        case setCursor(Cursor)
        case repaint
    }

    /// A captured pointer continues to drag its original slot across z-order
    /// changes. Geometry is always relative to the initial pointer and frame.
    enum Interaction: Equatable {
        case idle
        case pressingClose(slot: Int, inside: Bool)
        case dragging(slot: Int, pointerStart: Vec2, frameStart: MotionRect)
        case resizing(slot: Int, edge: ResizeEdge, pointerStart: Vec2, frameStart: MotionRect)

        var slot: Int? {
            switch self {
            case .idle: nil
            case .pressingClose(let slot, _), .dragging(let slot, _, _), .resizing(let slot, _, _, _): slot
            }
        }

        var closePressedSlot: Int? {
            if case .pressingClose(let slot, true) = self { return slot }
            return nil
        }

        mutating func step(_ event: InteractionEvent) -> [InteractionEffect] {
            switch (self, event) {
            case (.idle, .pointerDown(let slot, let hit, let position, let frame)):
                switch hit {
                case .closeButton:
                    self = .pressingClose(slot: slot, inside: true)
                    return [.focus(slot), .setCursor(.pointer), .repaint]
                case .titleBar:
                    self = .dragging(slot: slot, pointerStart: position, frameStart: frame)
                    return [.focus(slot), .setCursor(.grabbing)]
                case .resize(let edge):
                    self = .resizing(slot: slot, edge: edge, pointerStart: position, frameStart: frame)
                    return [.focus(slot), .setCursor(edge.cursor)]
                case .content: return []
                }
            case (.pressingClose(let slot, let wasInside), .pointerMove(let point, let limits)):
                let inside = limits.closeRect.map { contains($0, point) } == true
                self = .pressingClose(slot: slot, inside: inside)
                var effects: [InteractionEffect] = inside == wasInside ? [] : [.repaint]
                effects.append(.setCursor(inside ? .pointer : .default))
                return effects
            case (.dragging(let slot, let anchor, let frame), .pointerMove(let point, let limits)):
                let origin = Vec2(frame.x + finite(point.x - anchor.x), frame.y + finite(point.y - anchor.y))
                let next = clampOrigin(origin, size: frame.size, canvas: limits.canvas, titled: limits.titled)
                return [.setFrame(slot, .fromXYWH(next.x, next.y, frame.width, frame.height)), .setCursor(.grabbing)]
            case (.resizing(let slot, let edge, let anchor, let frame), .pointerMove(let point, let limits)):
                let delta = Vec2(point.x - anchor.x, point.y - anchor.y)
                return [.setFrame(slot, limits.resized(frame, edge: edge, delta: delta)), .setCursor(edge.cursor)]
            case (.pressingClose(let slot, _), .pointerUp(let point, let close)):
                self = .idle
                var effects: [InteractionEffect] = [.setCursor(.default), .repaint]
                if let close, contains(close, point) { effects.append(.requestClose(slot)) }
                return effects
            case (.dragging, .pointerUp), (.resizing, .pointerUp):
                self = .idle
                return [.setCursor(.default)]
            case (_, .cancel) where self != .idle:
                defer { self = .idle }
                if case .pressingClose = self { return [.setCursor(.default), .repaint] }
                return [.setCursor(.default)]
            case (_, .windowRemoved(let removed)) where slot == removed:
                self = .idle
                return [.setCursor(.default), .repaint]
            default: return []
            }
        }
    }
}
