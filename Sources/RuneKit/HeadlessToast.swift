import Rune

/// A toast and its region observe the same transitions. In particular a
/// focused action keeps the region active after the pointer has left it.
public protocol ToastObserving {
    associatedtype State
    func onHoverChangeHandler(_ handler: BoolHandler) -> Self
    func onFocusWithinChangeHandler(_ handler: BoolHandler) -> Self
}

public extension ToastObserving {
    func onHoverChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        onHoverChangeHandler(.init(f))
    }

    func onHoverChangeAny(_ f: @escaping (Bool, inout Tx) -> Void) -> Self {
        onHoverChangeHandler(.any(f))
    }

    func onFocusWithinChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        onFocusWithinChangeHandler(.init(f))
    }

    func onFocusWithinChangeAny(_ f: @escaping (Bool, inout Tx) -> Void) -> Self {
        onFocusWithinChangeHandler(.any(f))
    }
}

internal struct ToastObservers {
    var hover: BoolHandler?
    var focusWithin: BoolHandler?

    func apply<State>(_ element: El<State>) -> El<State> {
        var result = element
        if let hover { result = result.onHoverChangeHandler(hover) }
        if let focusWithin { result = result.onFocusWithinChangeHandler(focusWithin) }
        return result
    }
}

internal struct ToastPin {
    let left: Float?
    let top: Float?
    let right: Float?
    let bottom: Float?

    init(_ left: Float? = nil, _ top: Float? = nil, _ right: Float? = nil, _ bottom: Float? = nil) {
        self.left = left?.isFinite == true ? left : nil
        self.top = top?.isFinite == true ? top : nil
        self.right = right?.isFinite == true ? right : nil
        self.bottom = bottom?.isFinite == true ? bottom : nil
    }
}

public extension Headless {
    typealias ToastStack<Payload> = RuneKit.ToastStack<Payload>
    typealias ToastEntry<Payload> = RuneKit.ToastStackEntry<Payload>
    typealias ToastPlacement = RuneKit.ToastSlotPlacement
    typealias ToastTimer = RuneKit.ToastTimer
    typealias ToastPage = RuneKit.ToastPage
    typealias ToastStackState = RuneKit.ToastStackState
    typealias ToastEvent<Payload> = RuneKit.ToastEvent<Payload>
    typealias ToastEffect = RuneKit.ToastEffect
    typealias ToastMetrics = RuneKit.ToastMetrics

    /// Adds announcement semantics and lifecycle handlers to the supplied
    /// element without introducing another layout node.
    struct Toast<State>: ToastObserving {
        private let key: String
        private var body: El<State>?
        private var roleName = "status"
        private var live: LiveRegion?
        private var name: String?
        private var detail: String?
        private var nameKey: String?
        private var detailKey: String?
        private var escape: TxHandler?
        internal var observers = ToastObservers()

        public init(_ key: String) { self.key = key }
        public init(key: String) { self.init(key) }
        public static func alert(_ key: String) -> Self { Self(key).role("alert") }

        private func with(_ configure: (inout Self) -> Void) -> Self {
            var copy = self
            configure(&copy)
            return copy
        }

        public func content(_ element: El<State>) -> Self { with { $0.body = element } }
        public func role(_ role: String) -> Self { with { $0.roleName = kitNonblank(role) ?? $0.roleName } }
        public func liveRegion(_ live: LiveRegion) -> Self { with { $0.live = live } }
        public func label(_ label: String) -> Self { with { $0.name = kitNonblank(label) } }
        public func description(_ text: String) -> Self { with { $0.detail = text } }
        public func labelledBy(_ key: String) -> Self { with { $0.nameKey = kitNonblank(key) } }
        public func describedBy(_ key: String) -> Self { with { $0.detailKey = kitNonblank(key) } }
        public func onHoverChangeHandler(_ handler: BoolHandler) -> Self { with { $0.observers.hover = handler } }
        public func onFocusWithinChangeHandler(_ handler: BoolHandler) -> Self {
            with { $0.observers.focusWithin = handler }
        }
        public func onEscape(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
            onEscapeHandler(.init(f))
        }
        public func onEscapeHandler(_ handler: TxHandler) -> Self { with { $0.escape = handler } }

        public func build() -> El<State> {
            var root = (body ?? col()).key(key).role(roleName)
            if let name { root = root.label(name) }
            if let detail { root = root.description(detail) }
            if let nameKey { root = root.labelledBy(nameKey) }
            if let detailKey { root = root.describedBy(detailKey) }
            if let live { root = root.liveRegion(live) }
            root = observers.apply(root)
            if let escape { root = root.onEscapeHandler(escape) }
            return root
        }
    }

    /// A named notification landmark. The host controls the stack, placement
    /// and timeout policy, so callbacks can pause a whole stack together.
    struct ToastRegion<State>: ToastObserving {
        private var regionKey = "toast-region"
        private var name = "Notifications"
        private var items: [El<State>] = []
        private var spacing = ToastMetrics.gap
        private var placement = ToastPin()
        internal var observers = ToastObservers()

        public init() {}

        private func with(_ configure: (inout Self) -> Void) -> Self {
            var copy = self
            configure(&copy)
            return copy
        }

        public func key(_ value: String) -> Self { with { $0.regionKey = kitNonblank(value) ?? $0.regionKey } }
        public func label(_ value: String) -> Self { with { $0.name = kitNonblank(value) ?? $0.name } }
        public func toast(_ item: El<State>) -> Self { with { $0.items.append(item) } }
        public func toasts(_ items: some Sequence<El<State>>) -> Self { with { $0.items.append(contentsOf: items) } }
        public func gap(_ value: Float) -> Self {
            with { if value.isFinite { $0.spacing = max(0, value) } }
        }
        public func pin(_ left: Float?, _ top: Float?, _ right: Float?, _ bottom: Float?) -> Self {
            with { $0.placement = ToastPin(left, top, right, bottom) }
        }
        public func pin(left: Float? = nil, top: Float? = nil, right: Float? = nil, bottom: Float? = nil) -> Self {
            pin(left, top, right, bottom)
        }
        public func onHoverChangeHandler(_ handler: BoolHandler) -> Self { with { $0.observers.hover = handler } }
        public func onFocusWithinChangeHandler(_ handler: BoolHandler) -> Self {
            with { $0.observers.focusWithin = handler }
        }

        public func build() -> El<State> {
            observers.apply(col().key(regionKey).role(.region).label(name)
                .pin(top: placement.top, right: placement.right, bottom: placement.bottom, left: placement.left)
                .gap(spacing).children(items))
        }
    }
}
