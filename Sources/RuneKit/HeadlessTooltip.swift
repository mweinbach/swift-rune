import Rune

public let DEFAULT_TOOLTIP_OPEN_DELAY: Double = 0.6
public let DEFAULT_TOOLTIP_SKIP_DELAY: Double = 0.3
public let DEFAULT_HOVER_CARD_OPEN_DELAY: Double = 0.3
public let DEFAULT_HOVER_CARD_CLOSE_DELAY: Double = 0.2

public func tooltipKey(_ key: String) -> String { "\(key)-tooltip" }
public func hoverCardKey(_ key: String) -> String { "\(key)-card" }

public enum TooltipPhase: Sendable, Equatable {
    case closed, opening(due: Double), open, closing(due: Double)
    public init() { self = .closed }
}

public enum TooltipEvent: Sendable, Equatable {
    case triggerEnter(now: Double), triggerLeave(now: Double)
    case contentEnter(now: Double), contentLeave(now: Double)
    case focus(now: Double), blur(now: Double)
    case escape(now: Double), press(now: Double), tick(now: Double)

    fileprivate var time: Double {
        switch self {
        case .triggerEnter(let t), .triggerLeave(let t), .contentEnter(let t), .contentLeave(let t),
             .focus(let t), .blur(let t), .escape(let t), .press(let t), .tick(let t): return t
        }
    }
}

public enum TooltipEffect: Sendable, Equatable {
    case wakeAt(Double), opened, closed
}

/// Timings for hover and focus hints, in seconds. A card remains visible during
/// its close delay to let the pointer cross the gap from trigger to content.
public struct TooltipState: Sendable, Equatable {
    public private(set) var phase: TooltipPhase = .closed
    public private(set) var lastClosed: Double?
    private var openWait: Double
    private var closeWait: Double
    private var warmPeriod: Double = 0
    private var showsOnFocus = true
    private var isInteractive = true
    private var closesOnPress = true
    private var triggerHovered = false
    private var contentHovered = false
    private var focused = false

    public init() { self = .tooltip() }

    public init(openDelay: Double, closeDelay: Double) {
        openWait = Self.sanitize(openDelay)
        closeWait = Self.sanitize(closeDelay)
    }

    public static func tooltip() -> Self {
        Self(openDelay: DEFAULT_TOOLTIP_OPEN_DELAY, closeDelay: 0).skipDelay(DEFAULT_TOOLTIP_SKIP_DELAY)
    }

    public static func hoverCard() -> Self {
        Self(openDelay: DEFAULT_HOVER_CARD_OPEN_DELAY, closeDelay: DEFAULT_HOVER_CARD_CLOSE_DELAY)
            .openOnFocus(false).dismissOnPress(false)
    }

    private static func sanitize(_ delay: Double) -> Double { delay.isFinite ? max(0, delay) : 0 }

    private func with(_ change: (inout Self) -> Void) -> Self {
        var result = self
        change(&result)
        return result
    }

    public func openDelay(_ seconds: Double) -> Self { with { $0.openWait = Self.sanitize(seconds) } }
    public func closeDelay(_ seconds: Double) -> Self { with { $0.closeWait = Self.sanitize(seconds) } }
    public func skipDelay(_ seconds: Double) -> Self { with { $0.warmPeriod = Self.sanitize(seconds) } }
    public func openOnFocus(_ value: Bool) -> Self { with { $0.showsOnFocus = value } }
    public func interactive(_ value: Bool) -> Self { with { $0.isInteractive = value } }
    public func dismissOnPress(_ value: Bool) -> Self { with { $0.closesOnPress = value } }

    public var isOpen: Bool {
        switch phase {
        case .open, .closing: return true
        case .closed, .opening: return false
        }
    }

    public var nextDue: Double? {
        switch phase {
        case .opening(let due), .closing(let due): return due
        case .closed, .open: return nil
        }
    }

    public mutating func reset() {
        phase = .closed
        lastClosed = nil
        triggerHovered = false
        contentHovered = false
        focused = false
    }

    private mutating func considerClose(at time: Double) -> Effects<TooltipEffect> {
        guard !triggerHovered, !(contentHovered && isInteractive), !(focused && showsOnFocus) else { return .none }
        switch phase {
        case .closed, .closing: return .none
        case .opening:
            phase = .closed
            return .none
        case .open:
            guard closeWait > 0 else { return close(at: time) }
            let due = time + closeWait
            phase = .closing(due: due)
            return .one(.wakeAt(due))
        }
    }

    private mutating func close(at time: Double?) -> Effects<TooltipEffect> {
        let visible = isOpen
        lastClosed = time
        phase = .closed
        return visible ? .one(.closed) : .none
    }

    @discardableResult
    public mutating func step(_ event: TooltipEvent) -> Effects<TooltipEffect> {
        let now = event.time
        guard now.isFinite else { return .none }
        switch event {
        case .triggerEnter:
            triggerHovered = true
            switch phase {
            case .closed:
                let warm = warmPeriod > 0 && lastClosed.map { now >= $0 && now - $0 <= warmPeriod } == true
                if warm || openWait == 0 {
                    phase = .open
                    return .one(.opened)
                }
                let due = now + openWait
                phase = .opening(due: due)
                return .one(.wakeAt(due))
            case .closing: phase = .open
            case .open, .opening: break
            }
        case .triggerLeave:
            triggerHovered = false
            return considerClose(at: now)
        case .contentEnter:
            guard isInteractive else { return .none }
            contentHovered = true
            if case .closing = phase { phase = .open }
        case .contentLeave:
            contentHovered = false
            if isInteractive { return considerClose(at: now) }
        case .focus:
            focused = true
            guard showsOnFocus else { return .none }
            let wasVisible = isOpen
            phase = .open
            if !wasVisible { return .one(.opened) }
        case .blur:
            focused = false
            return considerClose(at: now)
        case .press where !closesOnPress: break
        case .escape, .press:
            contentHovered = false
            return close(at: nil)
        case .tick:
            guard let nextDue, now + 0.001 >= nextDue else { return .none }
            if case .closing = phase { return close(at: now) }
            phase = .open
            return .one(.opened)
        }
        return .none
    }
}

public extension Headless {
    typealias TooltipPhase = RuneKit.TooltipPhase
    typealias TooltipEvent = RuneKit.TooltipEvent
    typealias TooltipEffect = RuneKit.TooltipEffect
    typealias TooltipState = RuneKit.TooltipState
    enum TooltipKind {}
    enum HoverCardKind {}
    typealias Tooltip<State> = FloatingHint<State, TooltipKind>
    typealias HoverCard<State> = FloatingHint<State, HoverCardKind>

    /// A controlled floating surface. Its trigger wrapper stays mounted when the
    /// content closes so hover and focus handlers can drive a subsequent open.
    struct FloatingHint<State, Kind> {
        private let key: String
        private let surfaceKey: String
        private let defaultSurface: () -> El<State>
        private var triggerElement: El<State>?
        private var contentElement: El<State>?
        private var visible = false
        private var position = FloatingPlacement(.bottom)
        fileprivate var roleName: String?
        private var name: String?
        fileprivate var details: String?
        fileprivate var addDescription: Bool
        private var linkDescription = false
        private var triggerHover: BoolHandler?
        fileprivate var triggerFocus: BoolHandler?
        fileprivate var contentHover: BoolHandler?
        private var escape: TxHandler?

        fileprivate init(
            key: String, surface: String, role: String?, describe: Bool,
            defaultSurface: @escaping () -> El<State>
        ) {
            self.key = key
            surfaceKey = surface
            roleName = role
            addDescription = describe
            self.defaultSurface = defaultSurface
        }

        fileprivate func with(_ change: (inout Self) -> Void) -> Self {
            var result = self
            change(&result)
            return result
        }

        public func trigger(_ element: El<State>) -> Self { with { $0.triggerElement = element } }
        public func content(_ element: El<State>) -> Self { with { $0.contentElement = element } }
        public func open(_ value: Bool = true) -> Self { with { $0.visible = value } }
        public func contentWith(_ render: () -> El<State>) -> Self { visible ? content(render()) : self }
        public func placement(_ side: Placement) -> Self { floating(position.preferring(side)) }
        public func boundary(_ key: String) -> Self { floating(position.boundary(key)) }
        public func floating(_ placement: FloatingPlacement) -> Self { with { $0.position = placement } }
        public func gap(_ gap: Float) -> Self { floating(position.gap(gap)) }
        public func label(_ label: String) -> Self { with { $0.name = kitNonblank(label) } }
        public func describedBy(_ value: Bool = true) -> Self { with { $0.linkDescription = value } }
        public func onTriggerHoverHandler(_ handler: BoolHandler) -> Self { with { $0.triggerHover = handler } }
        public func onEscapeHandler(_ handler: TxHandler) -> Self { with { $0.escape = handler } }
        public func onEscape(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onEscapeHandler(TxHandler(f)) }
        public func build(layer: inout [El<State>]) -> El<State> { build(&layer) }

        public func build(_ layer: inout [El<State>]) -> El<State> {
            let anchorKey = triggerKey(key)
            var trigger = triggerElement
            if visible, addDescription, let name { trigger = trigger?.description(name) }
            if visible && linkDescription { trigger = trigger?.describedBy(surfaceKey) }
            var anchor = anchorTrigger(anchorKey, trigger)
            if let triggerHover { anchor = anchor.onHoverChangeHandler(triggerHover) }
            if let triggerFocus { anchor = anchor.onFocusWithinChangeHandler(triggerFocus) }
            guard visible else { return anchor }
            var content = (contentElement ?? defaultSurface()).key(surfaceKey)
            if let roleName { content = content.role(roleName) }
            if let name { content = content.label(name) }
            if let details { content = content.description(details) }
            if let contentHover { content = content.onHoverChangeHandler(contentHover) }
            if let escape { content = content.onEscapeHandler(escape) }
            layer.append(position.apply(content, anchorKey: anchorKey))
            return anchor
        }
    }
}

public extension Headless.FloatingHint where Kind == Headless.TooltipKind {
    init(_ key: String) {
        self.init(key: key, surface: tooltipKey(key), role: "tooltip", describe: true) { el() }
    }
    func describeTrigger(_ value: Bool) -> Self { with { $0.addDescription = value } }
    func onTriggerFocusHandler(_ f: BoolHandler) -> Self { with { $0.triggerFocus = f } }
    func onContentHoverHandler(_ f: BoolHandler) -> Self { with { $0.contentHover = f } }
    func onTriggerHover(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { onTriggerHoverHandler(.init(f)) }
    func onTriggerFocus(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { onTriggerFocusHandler(.init(f)) }
    func onContentHover(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { onContentHoverHandler(.init(f)) }
}

public extension Headless.FloatingHint where Kind == Headless.HoverCardKind {
    init(_ key: String) {
        self.init(key: key, surface: hoverCardKey(key), role: nil, describe: false) { col() }
    }
    func role(_ role: String) -> Self { with { $0.roleName = kitNonblank(role) } }
    func description(_ text: String) -> Self { with { $0.details = text } }
    func onHoverHandler(_ f: BoolHandler) -> Self { with { $0.contentHover = f } }
    func onHoverTx(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { onHoverHandler(.init(f)) }
    func onHover(_ f: @escaping (inout State, Bool) -> Void) -> Self { onHoverTx { state, over, _ in f(&state, over) } }
    func onTriggerHoverTx(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { onTriggerHoverHandler(.init(f)) }
    func onTriggerHover(_ f: @escaping (inout State, Bool) -> Void) -> Self { onTriggerHoverTx { state, over, _ in f(&state, over) } }
}
