import Foundation
import Rune
import RuneMotion

// MARK: - Toast & ToastStack (`rune_kit::toast` + `rune_kit::toast_stack`)

/// Variant / visual tone for `Toast` (`rune_kit::toast::Variant`).
public typealias ToastVariant = BadgeTone

/// Sonner stack layout & motion constants (`rune_kit::toast_stack`).
public enum ToastMetrics {
    public static let gap: Float = 12.0
    public static let peek: Float = 12.0
    public static let shrink: Float = 0.05
    public static let visible: Int = 3
    public static let moveSecs: Float = 0.28
    public static let fadeSecs: Float = 0.16
    public static let contentFadeSecs: Float = 0.4
    public static let toastWidth: Float = 320.0
    public static let regionRight: Float = 32.0
    public static let regionBottom: Float = 48.0
}

/// Item descriptor used by `Kit.toastStack(toasts:...)`.
public struct ToastEntry: Sendable, Equatable {
    public var id: String
    public var message: String
    public var description: String?
    public var tone: BadgeTone
    public var actionLabel: String?

    public init(
        id: String,
        message: String,
        description: String? = nil,
        tone: BadgeTone = .neutral,
        actionLabel: String? = nil
    ) {
        self.id = id
        self.message = message
        self.description = description
        self.tone = tone
        self.actionLabel = actionLabel
    }
}

/// Screen edge/corner placement for `ToastRegion` and `Kit.toastStack`.
public enum ToastPlacement: Sendable, Hashable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing
    case bottomCenter
}

/// Whether the window hosting the toast stack is shown (`rune_kit::toast_stack::ToastPage`).
public enum ToastPage: Sendable, Equatable, Hashable {
    case shown
    case hidden
}

/// Sonner stack interaction state (`rune_kit::toast_stack::ToastStackState`).
public enum ToastStackState: Sendable, Equatable, Hashable {
    case collapsed
    case expanded
    case held(left: Bool)

    public func expanded() -> Bool { isExpanded }
    public var isExpanded: Bool {
        self != .collapsed
    }
}

/// Auto-dismiss clock state for an entry in `ToastStack` (`rune_kit::toast_stack::ToastTimer`).
public enum ToastTimer: Sendable, Equatable {
    case forever
    case running(due: Double)
    case paused(left: Double)
}

/// Sonner toast entry stored in `ToastStack.entries` (`rune_kit::toast_stack::ToastEntry<O>`).
public struct ToastStackEntry<Payload> {
    public let id: UInt64
    public var key: String
    public var options: Payload
    public var timer: ToastTimer

    public init(id: UInt64, key: String, options: Payload, timer: ToastTimer) {
        self.id = id
        self.key = key
        self.options = options
        self.timer = timer
    }
}

extension ToastStackEntry: Equatable where Payload: Equatable {}

/// Events stepping the Sonner `ToastStack` machine (`rune_kit::toast_stack::ToastEvent`).
public enum ToastEvent<Payload> {
    case shown(key: String, options: Payload, secs: Double?, now: Double)
    case dismissed(id: UInt64?, now: Double)
    case pointerOver(now: Double)
    case pointerLeft(now: Double)
    case pressed(now: Double)
    case released(now: Double)
    case hotkey(now: Double)
    case escape(now: Double)
    case tick(now: Double)
    case page(ToastPage, now: Double)
}

/// Effects returned from `ToastStack.step(_:)` (`rune_kit::toast_stack::ToastEffect`).
public enum ToastEffect: Sendable, Equatable {
    case pulse(UInt64)
    case closed(UInt64)
    case wakeAt(Double)
}

/// Computed Sonner placement for a toast relative to the front toast (`rune_kit::toast_stack::ToastPlacement`).
public struct ToastSlotPlacement: Sendable, Equatable {
    public var lift: Float
    public var scale: Float
    public var height: Float
    public var content: Bool
    public var visible: Bool
    public var index: Int

    public init(lift: Float, scale: Float, height: Float, content: Bool, visible: Bool, index: Int) {
        self.lift = lift
        self.scale = scale
        self.height = height
        self.content = content
        self.visible = visible
        self.index = index
    }
}

/// Pure timer phase for an individual active toast slot.
public enum ToastTimerPhase: Sendable, Equatable {
    case armed(remaining: Double)
    case paused(remaining: Double)
    case expired

    public var isExpired: Bool {
        if case .expired = self { return true }
        return false
    }

    public var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }

    public var remaining: Double {
        switch self {
        case .armed(let r), .paused(let r): return r
        case .expired: return 0
        }
    }
}

/// Events consumed by `ToastTimerPhase.step(_:)`.
public enum ToastTimerEvent: Sendable, Equatable {
    case tick(Double)
    case pointerEnter
    case pointerLeave
    case dismiss
}

/// Effects emitted by `ToastTimerPhase.step(_:)`.
public enum ToastTimerEffect: Sendable, Equatable {
    case dismiss
}

extension ToastTimerPhase {
    @discardableResult
    public mutating func step(_ event: ToastTimerEvent) -> [ToastTimerEffect] {
        switch (self, event) {
        case (.expired, _):
            return []
        case (_, .dismiss):
            self = .expired
            return []
        case (.armed(let r), .pointerEnter):
            self = .paused(remaining: r)
            return []
        case (.paused(let r), .pointerLeave):
            self = .armed(remaining: r)
            return []
        case (.paused, .tick), (.paused, .pointerEnter), (.armed, .pointerLeave):
            return []
        case (.armed(let r), .tick(let dt)):
            guard dt > 0 else { return [] }
            if !r.isFinite {
                return []
            }
            let next = r - dt
            if next <= 0 {
                self = .expired
                return [.dismiss]
            }
            self = .armed(remaining: next)
            return []
        }
    }
}

/// Sonner toast stack state machine (`rune_kit::toast_stack::ToastStack<O>`), also preserving
/// bounded FIFO `visible`/`queued` slot helpers.
public struct ToastStack<Payload> {
    public struct Slot {
        public let id: UInt64
        public var payload: Payload
        public var duration: Double
        public var timer: ToastTimerPhase

        public init(id: UInt64, payload: Payload, duration: Double) {
            self.id = id
            self.payload = payload
            self.duration = duration
            self.timer = .armed(remaining: max(0, duration))
        }

        public var isPaused: Bool { timer.isPaused }
        public var remaining: Double { timer.remaining }
    }

    // Legacy FIFO state
    public var maxVisible: Int
    public var defaultDuration: Double
    public private(set) var visible: [Slot] = []
    public private(set) var queued: [Slot] = []
    private var nextId: UInt64 = 1

    // Upstream Sonner state
    private var issued: UInt64 = 0
    public private(set) var entries: [ToastStackEntry<Payload>] = []
    public private(set) var stackState: ToastStackState = .collapsed
    public private(set) var page: ToastPage = .shown

    public init(maxVisible: Int = ToastMetrics.visible, defaultDuration: Double = 4.0) {
        self.maxVisible = max(1, maxVisible)
        self.defaultDuration = max(0, defaultDuration)
    }

    // MARK: - Sonner Stack API (`toast_stack.rs`)

    public var front: ToastStackEntry<Payload>? { entries.last }

    /// Edit existing entries without changing the number of entries.
    public mutating func entriesMut<Result>(
        _ body: (inout [ToastStackEntry<Payload>]) throws -> Result
    ) rethrows -> Result {
        let count = entries.count
        defer { precondition(entries.count == count, "The number of toasts is fixed during editing") }
        return try body(&entries)
    }

    /// Current stack expansion/hold phase (`ToastStack::stack`).
    public var stack: ToastStackState { stackState }

    public var nextDue: Double? {
        entries.compactMap { entry in
            if case .running(let due) = entry.timer { return due }
            return nil
        }.min()
    }

    private var isClockPaused: Bool {
        stackState.isExpanded || page == .hidden
    }

    public func place(id: UInt64, height: (UInt64) -> Float) -> ToastSlotPlacement? {
        guard let at = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let index = entries.count - 1 - at
        let vis = index < ToastMetrics.visible
        let own = height(id)
        if stackState.isExpanded {
            let lift: Float = entries[(at + 1)...].reduce(0) { $0 + height($1.id) + ToastMetrics.gap }
            return ToastSlotPlacement(lift: lift, scale: 1.0, height: own, content: true, visible: vis, index: index)
        }
        if index == 0 {
            return ToastSlotPlacement(lift: 0.0, scale: 1.0, height: own, content: true, visible: vis, index: index)
        }
        let frontH = front.map { height($0.id) } ?? own
        let k = Float(index)
        return ToastSlotPlacement(
            lift: k * ToastMetrics.peek,
            scale: 1.0 - k * ToastMetrics.shrink,
            height: frontH,
            content: false,
            visible: vis,
            index: index
        )
    }

    @discardableResult
    public mutating func step(_ event: ToastEvent<Payload>) -> [ToastEffect] {
        let wasPaused = isClockPaused
        let beforeCount = entries.count
        var effects: [ToastEffect] = []
        let now: Double

        switch event {
        case .dismissed(let id, let t):
            if let id {
                entries.removeAll { $0.id == id }
            } else {
                entries.removeAll()
            }
            now = t

        case .shown(let key, let options, let secs, let t):
            effects.append(contentsOf: shown(key: key, options: options, secs: secs, now: t))
            now = t

        case .pointerOver(let t):
            if case .held = stackState {
                stackState = .held(left: false)
            } else {
                stackState = .expanded
            }
            now = t

        case .pointerLeft(let t):
            if case .held = stackState {
                stackState = .held(left: true)
            } else {
                stackState = .collapsed
            }
            now = t

        case .pressed(let t):
            stackState = .held(left: false)
            now = t

        case .released(let t):
            switch stackState {
            case .held(let left):
                stackState = left ? .collapsed : .expanded
            default:
                break
            }
            now = t

        case .hotkey(let t):
            if stackState == .collapsed {
                stackState = .expanded
            }
            now = t

        case .escape(let t):
            if stackState == .expanded {
                stackState = .collapsed
            }
            now = t

        case .tick(let t):
            entries.removeAll { entry in
                if case .running(let due) = entry.timer, t + 1e-3 >= due {
                    effects.append(.closed(entry.id))
                    return true
                }
                return false
            }
            now = t

        case .page(let nextPage, let t):
            page = nextPage
            now = t
        }

        if entries.count <= 1 && entries.count != beforeCount && stackState == .expanded {
            stackState = .collapsed
        }
        retime(wasPaused: wasPaused, now: now)
        if let due = nextDue {
            effects.append(.wakeAt(due))
        }
        return effects
    }

    private mutating func shown(key: String, options: Payload, secs: Double?, now: Double) -> [ToastEffect] {
        let timer: ToastTimer
        if let secs {
            timer = isClockPaused ? .paused(left: secs) : .running(due: now + secs)
        } else {
            timer = .forever
        }
        if let lastIndex = entries.indices.last, entries[lastIndex].key == key {
            entries[lastIndex].options = options
            entries[lastIndex].timer = timer
            return [.pulse(entries[lastIndex].id)]
        }
        entries.removeAll { $0.key == key }
        issued &+= 1
        entries.append(ToastStackEntry(id: issued, key: key, options: options, timer: timer))
        return []
    }

    private mutating func retime(wasPaused: Bool, now: Double) {
        switch (wasPaused, isClockPaused) {
        case (false, true):
            for i in entries.indices {
                if case .running(let due) = entries[i].timer {
                    entries[i].timer = .paused(left: max(0, due - now))
                }
            }
        case (true, false):
            for i in entries.indices {
                if case .paused(let left) = entries[i].timer {
                    entries[i].timer = .running(due: now + left)
                }
            }
        default:
            break
        }
    }

    // MARK: - Bounded FIFO Compatibility API

    public var queuedCount: Int { queued.count }
    public var totalCount: Int { visible.count + queued.count }
    public var isEmpty: Bool { visible.isEmpty && queued.isEmpty && entries.isEmpty }

    public func contains(id: UInt64) -> Bool {
        visible.contains(where: { $0.id == id })
            || queued.contains(where: { $0.id == id })
            || entries.contains(where: { $0.id == id })
    }

    @discardableResult
    public mutating func push(_ payload: Payload, duration: Double? = nil) -> UInt64 {
        let id = nextId
        nextId &+= 1
        let ttl = duration ?? defaultDuration
        let slot = Slot(id: id, payload: payload, duration: ttl)
        if visible.count < maxVisible {
            visible.append(slot)
        } else {
            queued.append(slot)
        }
        return id
    }

    @discardableResult
    public mutating func dismiss(id: UInt64) -> Bool {
        if let idx = visible.firstIndex(where: { $0.id == id }) {
            visible.remove(at: idx)
            promoteWaiting()
            return true
        }
        if let idx = queued.firstIndex(where: { $0.id == id }) {
            queued.remove(at: idx)
            return true
        }
        return false
    }

    public mutating func clear() {
        visible.removeAll()
        queued.removeAll()
        entries.removeAll()
    }

    public mutating func pause(id: UInt64) {
        guard let idx = visible.firstIndex(where: { $0.id == id }) else { return }
        _ = visible[idx].timer.step(.pointerEnter)
    }

    public mutating func resume(id: UInt64) {
        guard let idx = visible.firstIndex(where: { $0.id == id }) else { return }
        _ = visible[idx].timer.step(.pointerLeave)
    }

    @discardableResult
    public mutating func tick(_ dt: Double) -> [UInt64] {
        guard dt > 0 else { return [] }
        var dismissed: [UInt64] = []
        var kept: [Slot] = []
        kept.reserveCapacity(visible.count)

        for var slot in visible {
            let effects = slot.timer.step(.tick(dt))
            if effects.contains(.dismiss) || slot.timer.isExpired {
                dismissed.append(slot.id)
            } else {
                kept.append(slot)
            }
        }
        visible = kept
        promoteWaiting()
        return dismissed
    }

    public mutating func setMaxVisible(_ limit: Int) {
        maxVisible = max(1, limit)
        promoteWaiting()
    }

    private mutating func promoteWaiting() {
        while visible.count < maxVisible, !queued.isEmpty {
            visible.append(queued.removeFirst())
        }
    }
}

extension ToastStackEntry: Sendable where Payload: Sendable {}
extension ToastEvent: Sendable where Payload: Sendable {}
extension ToastStack.Slot: Sendable where Payload: Sendable {}
extension ToastStack: Sendable where Payload: Sendable {}
extension ToastStack.Slot: Equatable where Payload: Equatable {}
extension ToastStack: Equatable where Payload: Equatable {}

private enum ToastProgress {
    case value(Float)
    case paused(Float)
    case countdown(fraction: Float, period: Double, delay: Double, dueBits: UInt64)

    var fraction: Float {
        switch self {
        case .value(let fraction), .paused(let fraction), .countdown(let fraction, _, _, _): return fraction
        }
    }
}

/// Fluent toast card matching `rune_kit::toast::Toast` (`@opencode/ui` feedback/toast).
public struct Toast<State>: ToastObserving {
    public struct ActionItem {
        public var label: String
        public var primary: Bool
        public var handler: (inout State, inout Tx) -> Void
    }

    public var key: String
    public var titleText: String
    public var descriptionText: String?
    public var variant: ToastVariant
    public var customLead: El<State>?
    public var iconSvg: SVGIcon?
    public var iconColor: Color?
    public var actionItems: [ActionItem] = []
    public var closeHandler: ((inout State, inout Tx) -> Void)?
    public var showCloseWithoutHandler: Bool = false
    private var wrapsTitle = false
    private var contentChildren: [El<State>] = []
    private var cardWidth = ToastMetrics.toastWidth
    private var roleName = "status"
    private var live: LiveRegion?
    private var observers = ToastObservers()
    private var progressValue: ToastProgress?
    private var progressTint: Color?
    private var progressThickness: Float = 3

    public var message: String {
        get { titleText }
        set { titleText = newValue }
    }

    public init(key: String = "toast", title: String, variant: ToastVariant = .neutral) {
        self.key = key
        self.titleText = title
        self.variant = variant
    }

    public init(
        key: String = "toast",
        message: String,
        variant: ToastVariant = .neutral,
        actionLabel: String? = nil,
        onAction: ((inout State, inout Tx) -> Void)? = nil,
        onDismiss: ((inout State, inout Tx) -> Void)? = nil
    ) {
        self.key = key
        self.titleText = message
        self.variant = variant
        if let actionLabel, let onAction {
            self.actionItems = [ActionItem(label: actionLabel, primary: false, handler: onAction)]
        }
        self.closeHandler = onDismiss
    }

    public func key(_ value: String) -> Self { var c = self; c.key = value; return c }
    public func description(_ value: String?) -> Self { var c = self; c.descriptionText = value; return c }
    public func variant(_ value: ToastVariant) -> Self { var c = self; c.variant = value; return c }
    public func tone(_ value: BadgeTone) -> Self { variant(value) }
    public func icon(_ svg: SVGIcon, color: Color? = nil) -> Self {
        var c = self
        c.iconSvg = svg
        c.iconColor = color
        c.customLead = nil
        return c
    }
    public func lead(_ element: El<State>) -> Self {
        var c = self
        c.customLead = element
        c.iconSvg = nil
        return c
    }
    public func action(
        _ label: String,
        primary: Bool = true,
        onClick: @escaping (inout State, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.actionItems.append(ActionItem(label: label, primary: primary, handler: onClick))
        return c
    }
    public func onClose(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self
        c.closeHandler = handler
        return c
    }
    public func onDismiss(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        onClose(handler)
    }
    public func closable() -> Self {
        var c = self
        c.showCloseWithoutHandler = true
        return c
    }

    public init(_ key: String, _ title: String) {
        self.init(key: key, title: title)
    }

    private func with(_ configure: (inout Self) -> Void) -> Self {
        var copy = self
        configure(&copy)
        return copy
    }

    public func wrapTitle(_ enabled: Bool = true) -> Self { with { $0.wrapsTitle = enabled } }
    public func child(_ child: El<State>) -> Self { with { $0.contentChildren.append(child) } }
    public func width(_ width: Float) -> Self {
        with { if width.isFinite { $0.cardWidth = max(0, width) } }
    }
    public func role(_ role: String) -> Self { with { $0.roleName = kitNonblank(role) ?? $0.roleName } }
    public func liveRegion(_ live: LiveRegion) -> Self { with { $0.live = live } }
    public func onHoverChangeHandler(_ handler: BoolHandler) -> Self { with { $0.observers.hover = handler } }
    public func onFocusWithinChangeHandler(_ handler: BoolHandler) -> Self {
        with { $0.observers.focusWithin = handler }
    }
    public func onClose(_ f: @escaping (inout State) -> Void) -> Self { onClose { state, _ in f(&state) } }

    public func progress(_ fraction: Float) -> Self { with { $0.progressValue = .value(clampUnit(fraction)) } }
    public func progressColor(_ color: Color) -> Self { with { $0.progressTint = color } }
    public func progressHeight(_ height: Float) -> Self {
        with { if height.isFinite { $0.progressThickness = max(0, height) } }
    }

    /// Remaining fraction of a countdown. A permanent notification has no
    /// timer bar. Paused timers use their saved duration regardless of now.
    public static func countdownFraction(_ timer: ToastTimer, totalSecs: Double, now: Double) -> Float? {
        let remaining: Double
        switch timer {
        case .forever: return nil
        case .running(let due): remaining = due - now
        case .paused(let left): remaining = left
        }
        guard remaining.isFinite, totalSecs.isFinite, totalSecs > 0 else { return 0 }
        return Float(max(0, min(1, remaining / totalSecs)))
    }

    public func countdown(_ timer: ToastTimer, totalSecs: Double, now: Double) -> Self {
        with { toast in
            guard let fraction = Self.countdownFraction(timer, totalSecs: totalSecs, now: now) else {
                toast.progressValue = nil
                return
            }
            guard case .running(let due) = timer, fraction > 0 else {
                toast.progressValue = .paused(fraction)
                return
            }
            let remaining = due - now
            toast.progressValue = .countdown(
                fraction: fraction, period: min(remaining, totalSecs),
                delay: max(0, remaining - totalSecs), dueBits: due == 0 ? 0 : due.bitPattern)
        }
    }

    /// Retains the original Swift child keys such as "saved-dismiss".
    public func build(using kit: Kit) -> El<State> { render(kit, prefixed: true) }

    /// Uses local slot keys such as "title", "description" and "close".
    public func build(_ kit: Kit) -> El<State> { render(kit, prefixed: false) }

    private func render(_ kit: Kit, prefixed: Bool) -> El<State> {
        func part(_ name: String) -> String { prefixed ? "\(key)-\(name)" : name }
        let iconSize = kit.textSize(16)
        let lineHeight = kit.textSize(20)
        let (bgCol, fgCol, borderCol, toneIcon): (Color, Color, Color, SVGIcon?) = {
            switch variant {
            case .neutral: return (kit.c.layer01, kit.c.textBase, .transparent, nil)
            case .accent: return (kit.c.layer01, kit.c.textBase, kit.c.bgAccent.alpha(0.45), KitIcons.info)
            case .success: return (kit.c.success.bg, kit.c.success.fg, kit.c.success.border, KitIcons.check)
            case .warning: return (kit.c.warning.bg, kit.c.warning.fg, kit.c.warning.border, KitIcons.info)
            case .danger: return (kit.c.danger.bg, kit.c.danger.fg, kit.c.danger.border, KitIcons.circleX)
            case .info: return (kit.c.info.bg, kit.c.info.fg, kit.c.info.border, KitIcons.info)
            }
        }()

        let title: El<State> = text(titleText).key(part("title"))
            .font(kit.ty.uiMedium.lh(lineHeight)).color(fgCol).a11yHidden()
        var contentCol: El<State> = col()
            .key(part("content")).grow(1).minW(0).gap(4).a11yHidden()
            .child(wrapsTitle ? title.wrap(.wrap).wFull() : title.truncate())
        if let descriptionText, !descriptionText.isEmpty {
            contentCol = contentCol.child(
                text(descriptionText)
                    .key(part("description"))
                    .font(kit.ty.ui)
                    .color(variant == .neutral ? kit.c.textMuted : fgCol.alpha(0.85))
                    .wrap(.wrap).wFull()
                    .a11yHidden()
            )
        }

        var topRow: El<State> = row().key(part("top")).wFull().gap(12).itemsStart()
        if let customLead {
            topRow = topRow.child(el().key(part("icon")).w(iconSize).h(lineHeight).center().a11yHidden().child(customLead))
        } else if let svg = iconSvg ?? toneIcon {
            let tint = iconColor ?? ((variant == .accent) ? kit.c.textAccent : (variant == .neutral ? kit.c.iconBase : fgCol))
            topRow = topRow.child(el().key(part("icon")).w(iconSize).h(lineHeight).center().a11yHidden().child(Rune.icon(svg, size: iconSize).color(tint)))
        }
        topRow = topRow.child(contentCol)

        if closeHandler != nil || showCloseWithoutHandler {
            var closeBtn: El<State> = row()
                .key(prefixed ? "\(key)-dismiss" : "close")
                .role(.button)
                .label(RuneLabels.shared.label(for: .close))
                .size(lineHeight, lineHeight)
                .center()
                .rounded(4)
                .focusable()
                .focusRing(kit.c.borderFocus, offset: 0)
                .hover(kit.c.hover)
                .child(Rune.icon(kit.glyph.close, size: iconSize).color(kit.c.iconMuted).a11yHidden())
            if let closeHandler {
                closeBtn = closeBtn.onClick(closeHandler)
            }
            topRow = topRow.child(closeBtn)
        }

        var root: El<State> = col()
            .w(cardWidth)
            .p(12)
            .gap(12)
            .rounded(8)
            .bg(bgCol)
            .shadows(kit.shadowLayers(kit.elevation.floating))
        if borderCol.a > 0 {
            root = root.border(1.0, borderCol)
        }
        root = root.child(topRow).children(contentChildren)

        if !actionItems.isEmpty {
            var actionsRow: El<State> = row().key(part("actions")).pl(28).gap(8).flexWrap()
            for (idx, act) in actionItems.enumerated() {
                let buttonVariant: ButtonVariant = act.primary ? .neutral : .ghost
                let actionKey = part(idx == 0 ? "action" : "action-\(idx)")
                if prefixed {
                    actionsRow = actionsRow.child(kit.button(
                        key: actionKey, act.label, variant: buttonVariant, size: .sm, onClick: act.handler
                    ))
                } else {
                    actionsRow = actionsRow.child(Button<State>(key: actionKey, act.label)
                        .variant(buttonVariant).controlSize(.regular).onPress(act.handler).build(kit))
                }
            }
            root = root.child(actionsRow)
        }
        if let progressValue {
            let fill: El<State> = el().key("progress-fill").hFull().wFrac(progressValue.fraction)
                .bg(progressTint ?? kit.c.borderActive).a11yHidden()
            var track: El<State> = row().key("progress").pin(right: 0, bottom: 0, left: 0)
                .h(progressThickness).bg(kit.c.surfaceBase).clipSoft(0).a11yHidden()
            switch progressValue {
            case .value:
                track = track.child(fill)
            case .paused:
                track = track.instantChanges().child(
                    row().key("progress-paused").wFull().hFull().transition(.none).a11yHidden()
                        .child(fill.transition(.none)))
            case let .countdown(_, period, delay, dueBits):
                // A new deadline restarts even if the duration is identical.
                let bits = String(dueBits, radix: 16)
                let key = "progress-run-" + String(repeating: "0", count: 16 - bits.count) + bits
                var spec = LoopSpec.slide(period: period, from: .zero, to: Vec2(-1, 0))
                    .easing(.linear).followClock()
                spec.delay = delay
                track = track.instantChanges().child(
                    row().key(key).wFull().hFull().transition(.none).a11yHidden()
                        .child(fill.mirrorInRtl().transition(.none).looping(spec).loopTimes(1)))
            }
            let clip: El<State> = el().key("progress-clip").pin(top: 0, right: 0, bottom: 0, left: 0)
                .clipRounded(8).a11yHidden().child(track)
            root = root.child(clip)
        }
        var toast = Headless.Toast<State>(key).role(roleName).label(titleText).content(root)
        if let descriptionText { toast = toast.description(descriptionText) }
        if let live { toast = toast.liveRegion(live) }
        else if prefixed && roleName == "status" { toast = toast.liveRegion(.polite) }
        toast.observers = observers
        return toast.build().transition(.move(edge: .bottom))
            .animate(Spring(duration: ToastMetrics.moveSecs, bounce: 0))
    }
}

/// A notification landmark pinned over the viewport. Swift's standard
/// placements remain available alongside explicit per-edge insets.
public struct ToastRegion<State>: ToastObserving {
    public var key: String
    public var placement: ToastPlacement
    public var rightInset: Float
    public var bottomInset: Float
    public var inset: Float
    public var gap: Float
    public var zIndex: Int
    public var children: [El<State>]
    private var insets: ToastPin?
    private var observers = ToastObservers()
    private var name = "Notifications"

    public init(
        key: String = "toast-region",
        placement: ToastPlacement = .bottomTrailing,
        inset: Float? = nil,
        gap: Float = ToastMetrics.gap,
        zIndex: Int = 95,
        children: [El<State>] = []
    ) {
        self.key = key
        self.placement = placement
        self.rightInset = inset ?? ToastMetrics.regionRight
        self.bottomInset = inset ?? ToastMetrics.regionBottom
        self.inset = inset ?? ToastMetrics.regionRight
        self.gap = gap
        self.zIndex = zIndex
        self.children = children
    }

    public func child(_ element: El<State>) -> Self {
        var copy = self
        copy.children.append(element)
        return copy
    }

    public func toast(_ element: El<State>) -> Self {
        child(element)
    }

    public func label(_ value: String) -> Self {
        var copy = self
        if let value = kitNonblank(value) { copy.name = value }
        return copy
    }
    public func gap(_ value: Float) -> Self {
        var copy = self
        if value.isFinite { copy.gap = max(0, value) }
        return copy
    }
    public func pin(_ left: Float?, _ top: Float?, _ right: Float?, _ bottom: Float?) -> Self {
        var copy = self
        copy.insets = ToastPin(left, top, right, bottom)
        return copy
    }
    public func pin(left: Float? = nil, top: Float? = nil, right: Float? = nil, bottom: Float? = nil) -> Self {
        pin(left, top, right, bottom)
    }
    public func onHoverChangeHandler(_ handler: BoolHandler) -> Self {
        var copy = self
        copy.observers.hover = handler
        return copy
    }
    public func onFocusWithinChangeHandler(_ handler: BoolHandler) -> Self {
        var copy = self
        copy.observers.focusWithin = handler
        return copy
    }

    public func build(_ kit: Kit) -> El<State> { build() }

    public func build() -> El<State> {
        var region = Headless.ToastRegion<State>().key(key).label(name).gap(gap).toasts(children)
        region.observers = observers
        if let insets {
            return region.pin(insets.left, insets.top, insets.right, insets.bottom).build().z(zIndex)
        }
        switch placement {
        case .topLeading:
            return region.pin(left: inset, top: inset).build().itemsStart().z(zIndex)
        case .topTrailing:
            return region.pin(top: rightInset, right: rightInset).build().itemsEnd().z(zIndex)
        case .bottomLeading:
            return region.pin(left: inset, bottom: bottomInset).build().itemsStart().z(zIndex)
        case .bottomTrailing:
            return region.pin(right: rightInset, bottom: bottomInset).build().itemsEnd().z(zIndex)
        case .bottomCenter:
            return region.pin(left: inset, right: inset, bottom: bottomInset).build().itemsCenter().z(zIndex)
        }
    }
}

extension Kit {
    /// Positioned stack of active toast notifications (`Kit::toast_stack`).
    public func toastStack<State>(
        key: String = "toast-region",
        toasts: [ToastEntry],
        placement: ToastPlacement = .bottomTrailing,
        onDismiss: @escaping (inout State, String) -> Void
    ) -> El<State> {
        var region = ToastRegion<State>(key: key, placement: placement)
        for entry in toasts {
            let entryId = entry.id
            region = region.child(
                Toast<State>(
                    key: "\(key)-\(entryId)",
                    message: entry.message,
                    variant: entry.tone,
                    onDismiss: { s, _ in onDismiss(&s, entryId) }
                )
                .description(entry.description)
                .build(using: self)
            )
        }
        return region.build()
    }

    /// Renders a `ToastStack` queue with per-toast hover pause/resume and dismiss callbacks.
    public func toastStack<State, Payload>(
        key: String = "toast-region",
        _ stack: ToastStack<Payload>,
        placement: ToastPlacement = .bottomTrailing,
        hoverKeyPath: WritableKeyPath<State, ToastStack<Payload>>? = nil,
        render: (ToastStack<Payload>.Slot) -> Toast<State>
    ) -> El<State> {
        var region = ToastRegion<State>(key: key, placement: placement)
        for slot in stack.visible {
            var toastEl = render(slot).build(using: self)
            if let hoverKeyPath {
                let slotId = slot.id
                toastEl = toastEl.chainOnHoverChangeHandler(.init { (s: inout State, inside, _) in
                    if inside {
                        s[keyPath: hoverKeyPath].pause(id: slotId)
                    } else {
                        s[keyPath: hoverKeyPath].resume(id: slotId)
                    }
                })
            }
            region = region.child(toastEl)
        }
        return region.build()
    }

    public func toast<State>(
        key: String,
        message: String,
        tone: BadgeTone = .neutral,
        actionLabel: String,
        onAction: @escaping (inout State, inout Tx) -> Void,
        onDismiss: ((inout State) -> Void)? = nil
    ) -> El<State> {
        Toast<State>(
            key: key,
            message: message,
            variant: tone,
            actionLabel: actionLabel,
            onAction: onAction,
            onDismiss: onDismiss.map { handler in { s, _ in handler(&s) } }
        ).build(using: self)
    }
}
