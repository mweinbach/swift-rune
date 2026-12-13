import Rune

public func sheetKey(_ key: String) -> String { "\(key)-sheet" }
public func sheetLayerKey(_ key: String) -> String { "\(key)-layer" }
public func sheetGrabberKey(_ key: String) -> String { "\(key)-grabber" }

private func nonnegative(_ value: Float, _ fallback: Float = 0) -> Float {
    value.isFinite ? max(value, 0) : fallback
}

public enum SheetDetent: Sendable, Hashable {
    case medium, large

    public func fraction(_ config: SheetConfig) -> Float {
        self == .medium ? config.mediumFraction : config.largeFraction
    }

    public func height(_ metrics: SheetMetrics, config: SheetConfig) -> Float {
        min(max(0, metrics.viewportHeight * fraction(config)), metrics.maxSheetHeight(config.topMargin))
    }
}

public enum SheetDesktopPresentation: Sendable, Hashable { case dialog, popover, sheet }
public enum SheetPresentation: Sendable, Hashable { case sheet, dialog, popover }

/// Height stops and release thresholds for both the headless and styled sheet.
public struct SheetConfig: Sendable, Equatable {
    public static let defaultMediumFraction: Float = 0.50
    public static let defaultLargeFraction: Float = 0.92
    public static let defaultDesktopBreakpoint: Float = 640
    public static let defaultSnapVelocity: Float = 350
    public static let defaultDismissVelocity: Float = 600
    public static let defaultDismissFraction: Float = 0.35
    public static let defaultTopMargin: Float = 12

    public var mediumFraction = Self.defaultMediumFraction
    public var largeFraction = Self.defaultLargeFraction
    public var allowMedium = true
    public var allowLarge = true
    public var dismissible = true
    public var desktopBreakpoint = Self.defaultDesktopBreakpoint
    public var desktopPresentation = SheetDesktopPresentation.dialog
    public var snapVelocity = Self.defaultSnapVelocity
    public var dismissVelocity = Self.defaultDismissVelocity
    public var dismissFraction = Self.defaultDismissFraction
    public var topMargin = Self.defaultTopMargin

    public init() {}

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func mediumFraction(_ value: Float) -> Self {
        with {
            $0.mediumFraction = value.isFinite ? min(0.95, max(0.15, value)) : Self.defaultMediumFraction
            $0.largeFraction = max($0.largeFraction, $0.mediumFraction)
        }
    }

    public func largeFraction(_ value: Float) -> Self {
        with { $0.largeFraction = value.isFinite ? min(1, max(mediumFraction, value)) : Self.defaultLargeFraction }
    }

    public func detents(_ detents: [SheetDetent]) -> Self {
        with {
            $0.allowMedium = detents.isEmpty || detents.contains(.medium)
            $0.allowLarge = detents.isEmpty || detents.contains(.large)
        }
    }

    public func dismissible(_ enabled: Bool) -> Self { with { $0.dismissible = enabled } }

    public func desktopBreakpoint(_ width: Float) -> Self {
        with { $0.desktopBreakpoint = nonnegative(width, Self.defaultDesktopBreakpoint) }
    }

    public func desktopPresentation(_ presentation: SheetDesktopPresentation) -> Self {
        with { $0.desktopPresentation = presentation }
    }

    public func snapVelocity(_ velocity: Float) -> Self {
        with { $0.snapVelocity = nonnegative(velocity, Self.defaultSnapVelocity) }
    }

    public func dismissVelocity(_ velocity: Float) -> Self {
        with { $0.dismissVelocity = nonnegative(velocity, Self.defaultDismissVelocity) }
    }

    public func dismissFraction(_ value: Float) -> Self {
        with { $0.dismissFraction = value.isFinite ? min(0.95, max(0.05, value)) : Self.defaultDismissFraction }
    }

    public func topMargin(_ points: Float) -> Self {
        with { $0.topMargin = nonnegative(points, Self.defaultTopMargin) }
    }

    public var hasBothDetents: Bool { allowMedium && allowLarge }
    public var lowestDetent: SheetDetent { allowMedium || !allowLarge ? .medium : .large }
    public var highestDetent: SheetDetent { allowLarge || !allowMedium ? .large : .medium }

    public func clampDetent(_ detent: SheetDetent) -> SheetDetent {
        if detent == .medium ? allowMedium : allowLarge { return detent }
        return lowestDetent
    }

    public func resolvePresentation(_ viewportWidth: Float) -> SheetPresentation {
        if nonnegative(viewportWidth) < desktopBreakpoint { return .sheet }
        switch desktopPresentation {
        case .dialog: return .dialog
        case .popover: return .popover
        case .sheet: return .sheet
        }
    }
}

public struct SheetMetrics: Sendable, Equatable {
    public var viewportWidth: Float
    public var viewportHeight: Float
    public var safeTop: Float
    public var safeBottom: Float
    public var keyboardInset: Float

    public init(viewport: Vec2 = .zero, safeArea: [Float] = [], keyboardInset: Float = 0) {
        viewportWidth = nonnegative(viewport.x)
        viewportHeight = nonnegative(viewport.y)
        safeTop = nonnegative(safeArea.first ?? 0)
        safeBottom = nonnegative(safeArea.count > 2 ? safeArea[2] : 0)
        self.keyboardInset = nonnegative(keyboardInset)
    }

    public var bottomInset: Float { max(safeBottom, keyboardInset) }

    public func maxSheetHeight(_ topMargin: Float) -> Float {
        max(0, viewportHeight - safeTop - nonnegative(topMargin) - keyboardInset)
    }

    public func layout(_ detent: SheetDetent, config: SheetConfig) -> SheetLayout {
        let ceiling = maxSheetHeight(config.topMargin)
        let medium = min(ceiling, max(0, viewportHeight * config.mediumFraction))
        let large = min(ceiling, max(medium, viewportHeight * config.largeFraction))
        func height(_ stop: SheetDetent) -> Float { stop == .medium ? medium : large }
        return SheetLayout(
            height: height(config.clampDetent(detent)), mediumHeight: medium, largeHeight: large,
            lowestHeight: height(config.lowestDetent), highestHeight: height(config.highestDetent),
            maxHeight: ceiling, bottomOffset: keyboardInset, contentBottomPadding: max(0, safeBottom - keyboardInset)
        )
    }
}

public struct SheetLayout: Sendable, Equatable {
    public var height: Float
    public var mediumHeight: Float
    public var largeHeight: Float
    public var lowestHeight: Float
    public var highestHeight: Float
    public var maxHeight: Float
    public var bottomOffset: Float
    public var contentBottomPadding: Float
}

public enum SheetPhase: Sendable, Equatable {
    case closed
    case open
    case dragging(startHeight: Float, dragDY: Float, velocityY: Float)

    public var isClosed: Bool { self == .closed }
    public var isOpen: Bool { !isClosed }
    public var isDragging: Bool {
        if case .dragging = self { return true }
        return false
    }
}

public enum SheetEvent: Sendable, Equatable {
    case open(detent: SheetDetent? = nil)
    case close
    case setDetent(SheetDetent)
    case dragStart(metrics: SheetMetrics, now: Double)
    case dragMove(dy: Float, metrics: SheetMetrics, now: Double)
    case dragEnd(dy: Float, metrics: SheetMetrics, now: Double)
    case dragCancel
}

public enum SheetEffect: Sendable, Equatable {
    case opened(SheetDetent)
    case detentChanged(SheetDetent)
    case snapped(SheetDetent)
    case dismissed
}

/// Drag distances are measured down from the original grabber position.
/// The logical detent remains stable until release.
public struct SheetState: Sendable, Equatable {
    public var config: SheetConfig
    public private(set) var phase = SheetPhase.closed
    public private(set) var reducedMotion = false
    private var stop: SheetDetent
    private var lastDY: Float = 0
    private var lastTime: Double = 0
    private var lastMoveTime: Double = 0
    private var hasVelocity = false

    public init(config: SheetConfig = .init()) {
        self.config = config
        stop = config.lowestDetent
    }

    public static func withConfig(_ config: SheetConfig) -> Self { .init(config: config) }
    public mutating func setConfig(_ config: SheetConfig) {
        self.config = config
        stop = config.clampDetent(stop)
    }

    public var isOpen: Bool { phase.isOpen }
    public var isDragging: Bool { phase.isDragging }
    public var detent: SheetDetent { config.clampDetent(stop) }
    public mutating func setReducedMotion(_ reduced: Bool) { reducedMotion = reduced }

    @discardableResult public mutating func open() -> Effects<SheetEffect> { step(.open()) }
    @discardableResult public mutating func openAt(_ detent: SheetDetent) -> Effects<SheetEffect> {
        step(.open(detent: detent))
    }
    @discardableResult public mutating func close() -> Effects<SheetEffect> { step(.close) }
    @discardableResult public mutating func setDetent(_ detent: SheetDetent) -> Effects<SheetEffect> {
        step(.setDetent(detent))
    }
    @discardableResult public mutating func toggleDetent() -> Effects<SheetEffect> {
        guard config.hasBothDetents else { return .none }
        return setDetent(detent == .medium ? .large : .medium)
    }

    public func visualDragDY(_ metrics: SheetMetrics) -> Float {
        guard case let .dragging(start, dy, _) = phase else { return 0 }
        let layout = metrics.layout(detent, config: config)
        let up = max(0, layout.highestHeight - start)
        func rubberBand(_ excess: Float) -> Float {
            guard excess.isFinite, excess > 0 else { return 0 }
            return (excess / (excess + 56)) * 56
        }
        if dy < -up { return -(up + rubberBand(-dy - up)) }
        if !config.dismissible {
            let down = max(0, start - layout.lowestHeight)
            if dy > down { return down + rubberBand(dy - down) }
        }
        return min(dy, start + layout.bottomOffset)
    }

    public func scrimOpacity(_ metrics: SheetMetrics) -> Float {
        switch phase {
        case .closed: return 0
        case .open: return 1
        case let .dragging(start, _, _):
            let layout = metrics.layout(detent, config: config)
            guard layout.lowestHeight > 0, config.dismissible else { return 1 }
            return min(1, max(0, start - visualDragDY(metrics)) / layout.lowestHeight)
        }
    }

    @discardableResult public mutating func step(_ event: SheetEvent) -> Effects<SheetEffect> {
        switch event {
        case .open(let detent):
            let wasOpen = isOpen
            let previous = stop
            stop = config.clampDetent(detent ?? stop)
            phase = .open
            resetVelocity()
            if !wasOpen { return .one(.opened(stop)) }
            return previous == stop ? .none : .one(.detentChanged(stop))
        case .close:
            resetVelocity()
            guard isOpen else { return .none }
            phase = .closed
            return .one(.dismissed)
        case .setDetent(let detent):
            let previous = stop
            stop = config.clampDetent(detent)
            if isDragging {
                phase = .open
                resetVelocity()
            }
            return isOpen && stop != previous ? .one(.detentChanged(stop)) : .none
        case let .dragStart(metrics, now):
            guard isOpen else { return .none }
            let start = metrics.layout(detent, config: config).height
            phase = .dragging(startHeight: start, dragDY: 0, velocityY: 0)
            resetVelocity(at: now.isFinite ? now : 0)
            return .none
        case let .dragMove(distance, _, now), let .dragEnd(distance, _, now):
            guard case let .dragging(start, _, previous) = phase else { return .none }
            let dy = distance.isFinite ? distance : 0
            let time = now.isFinite ? now : 0
            let velocity = recordVelocity(dy, now: time, previous: previous)
            if case let .dragEnd(_, metrics, _) = event {
                let fresh = hasVelocity && time - lastMoveTime <= 0.12 ? velocity : 0
                resetVelocity()
                return resolveRelease(start: start, dy: dy, velocity: fresh, metrics: metrics)
            }
            phase = .dragging(startHeight: start, dragDY: dy, velocityY: velocity)
            return .none
        case .dragCancel:
            guard isDragging else { return .none }
            phase = .open
            resetVelocity()
            return .one(.snapped(detent))
        }
    }

    private mutating func resetVelocity(at now: Double = 0) {
        lastDY = 0
        lastTime = now
        lastMoveTime = now
        hasVelocity = false
    }

    private mutating func recordVelocity(_ dy: Float, now: Double, previous: Float) -> Float {
        let dt = now - lastTime
        let delta = dy - lastDY
        let moved = abs(delta) > Float.ulpOfOne
        defer {
            if moved || dt >= 1e-4 {
                lastDY = dy
                lastTime = now
            }
        }
        if dt >= 1e-4, moved {
            let instant = delta / Float(dt)
            lastMoveTime = now
            defer { hasVelocity = true }
            return hasVelocity ? 0.65 * instant + (1 - 0.65) * previous : instant
        }
        if dt >= 0.12 {
            hasVelocity = false
            return 0
        }
        return previous
    }

    private mutating func resolveRelease(
        start: Float, dy: Float, velocity: Float, metrics: SheetMetrics
    ) -> Effects<SheetEffect> {
        let from = detent
        let layout = metrics.layout(from, config: config)
        let height = start - dy
        let cutoff = layout.lowestHeight * (1 - config.dismissFraction)
        let upward = velocity <= -config.snapVelocity
        let downward = velocity >= config.snapVelocity
        if config.dismissible, !upward, dy > 0 {
            let flick = velocity >= config.dismissVelocity && (from == config.lowestDetent || height < layout.lowestHeight)
            if height <= cutoff || flick {
                phase = .closed
                return .one(.dismissed)
            }
        }
        let target: SheetDetent
        if !config.hasBothDetents { target = from }
        else if upward { target = .large }
        else if downward { target = .medium }
        else { target = height >= (layout.mediumHeight + layout.largeHeight) / 2 ? .large : .medium }
        phase = .open
        stop = target
        return from == target ? .one(.snapped(target)) : .two(.detentChanged(target), .snapped(target))
    }
}
