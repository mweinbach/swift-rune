import Rune

public enum CopyButtonPhase: Equatable, Sendable {
    case idle
    case copied(attempt: AttemptToken, due: Double)
}

public enum CopyButtonEvent: Equatable, Sendable {
    case copied(now: Double, duration: Double)
    case tick(now: Double)
    case timeout(attempt: AttemptToken)
    case reset
}

public enum CopyButtonEffect: Equatable, Sendable {
    case wakeAt(attempt: AttemptToken, due: Double)
}

/// The owner can poll at its regular frame time or send the matching timeout.
/// Each copy rearms the timer so stale callbacks cannot clear newer feedback.
public struct CopyButtonState: Equatable, Sendable {
    private var sequence = Seq()
    public private(set) var phase = CopyButtonPhase.idle

    public init() {}

    public var isCopied: Bool { due != nil }
    public var due: (attempt: AttemptToken, due: Double)? {
        guard case let .copied(attempt, due) = phase else { return nil }
        return (attempt, due)
    }

    @discardableResult
    public mutating func step(_ event: CopyButtonEvent) -> Effects<CopyButtonEffect> {
        switch event {
        case let .copied(now, duration):
            let due = now + duration
            guard duration > 0, duration.isFinite, now.isFinite, due.isFinite else {
                phase = .idle
                return .none
            }
            let attempt = sequence.nextAttempt()
            phase = .copied(attempt: attempt, due: due)
            return .one(.wakeAt(attempt: attempt, due: due))
        case let .tick(now):
            if now.isFinite, let due, now >= due.due { phase = .idle }
        case let .timeout(attempt):
            if attempt == due?.attempt { phase = .idle }
        case .reset:
            phase = .idle
        }
        return .none
    }

    @discardableResult
    public mutating func trigger(_ now: Double, duration: Double) -> Effects<CopyButtonEffect> {
        step(.copied(now: now, duration: duration))
    }

    public mutating func triggerTx(_ duration: Double, _ tx: inout Tx) {
        for case let .wakeAt(_, due) in trigger(tx.clock, duration: duration) { tx.wakeAt(due) }
    }

    @discardableResult
    public mutating func poll(_ now: Double) -> Bool {
        let before = isCopied
        step(.tick(now: now))
        return before != isCopied
    }

    @discardableResult
    public mutating func reset() -> Bool {
        let before = isCopied
        step(.reset)
        return before
    }
}

/// Copies an exact payload, produces it on demand, or defers the entire
/// clipboard operation to a press handler. Binding adds timed feedback to
/// automatic copies. A deferred handler decides when the write succeeded.
/// The copy request and optional announcement precede the app callback.
public struct CopyButton<State> {
    public static var defaultDuration: Double { 2 }
    private let key: String
    private enum Source {
        case text(String)
        case lazy((inout State) -> String?)
        case deferred
    }
    private let source: Source
    private var labelText: String?
    private var copiedText: String?
    private var showsLabel = false
    private var restIcon: SVGIcon?
    private var successIcon: SVGIcon?
    private var successColor: Color?
    private var buttonVariant = ButtonVariant.neutral
    private var glyphVariant = IconButtonVariant.ghostMuted
    private var size = ControlSize.regular
    private var visualState = ControlVisualState.rest
    private var isCopied = false
    private var seconds: Double = Self.defaultDuration
    private var tip: String?
    private var copiedTip: String?
    private var shortcutText: String?
    private var announces = true
    private var binding: WritableKeyPath<State, CopyButtonState>?
    private var didCopy: TxHandler?

    public init(key: String = "copy", _ value: String) {
        self.key = key
        self.source = .text(value)
    }

    private init(key: String, source: Source) {
        self.key = key
        self.source = source
    }

    /// Resolve the current value only when pressed. A nil result skips
    /// the copy, timed feedback, announcement and post-copy callback.
    public static func lazy(key: String = "copy", _ provider: @escaping (inout State) -> String?) -> Self {
        Self(key: key, source: .lazy(provider))
    }

    public static func lazyAny(key: String = "copy", _ provider: @escaping () -> String?) -> Self {
        .lazy(key: key) { _ in provider() }
    }

    public static func deferred(key: String = "copy") -> Self { Self(key: key, source: .deferred) }

    public static func onPressTx(key: String = "copy", _ action: @escaping (inout State, inout Tx) -> Void) -> Self {
        .deferred(key: key).onCopy(action)
    }

    private func with(_ f: (inout Self) -> Void) -> Self { var c = self; f(&c); return c }
    public func showLabel(_ on: Bool = true) -> Self { with { $0.showsLabel = on } }
    public func label(_ text: String) -> Self { with { $0.labelText = kitNonblank(text) } }
    public func copiedLabel(_ text: String) -> Self { with { $0.copiedText = kitNonblank(text) } }
    public func icon(_ glyph: SVGIcon) -> Self { with { $0.restIcon = glyph } }
    public func copiedIcon(_ glyph: SVGIcon) -> Self { with { $0.successIcon = glyph } }
    public func copiedColor(_ color: Color) -> Self { with { $0.successColor = color } }
    public func variant(_ variant: ButtonVariant) -> Self { with { $0.buttonVariant = variant } }
    public func iconVariant(_ variant: IconButtonVariant) -> Self { with { $0.glyphVariant = variant } }
    public func controlSize(_ size: ControlSize) -> Self { with { $0.size = size } }
    public func state(_ state: ControlVisualState) -> Self { with { $0.visualState = state } }
    public func disabled(_ on: Bool = true) -> Self { on ? state(.disabled) : self }
    public func copied(_ on: Bool = true) -> Self { with { $0.isCopied = on } }
    public func duration(_ seconds: Double) -> Self { seconds.isFinite ? with { $0.seconds = max(seconds, 0) } : self }
    public func help(_ text: String) -> Self { with { $0.tip = kitNonblank(text) } }
    public func copiedHelp(_ text: String) -> Self { with { $0.copiedTip = kitNonblank(text) } }
    public func shortcut(_ text: String) -> Self { with { $0.shortcutText = kitNonblank(text) } }
    public func announce(_ on: Bool) -> Self { with { $0.announces = on } }
    public func bind(_ current: CopyButtonState, _ path: WritableKeyPath<State, CopyButtonState>) -> Self {
        with { $0.isCopied = current.isCopied; $0.binding = path }
    }
    public func onCopy(_ handler: TxHandler) -> Self { with { $0.didCopy = handler } }
    public func onCopyHandler(_ handler: TxHandler) -> Self { onCopy(handler) }
    public func onCopy(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onCopy(TxHandler(f)) }
    public func onCopyAny(_ f: @escaping (inout Tx) -> Void) -> Self { onCopy(.any(f)) }

    public func build(_ k: Kit) -> El<State> {
        let feedback = copiedText ?? "Copied"
        let label = isCopied ? feedback : (labelText ?? RuneLabels.shared.label(for: .copy))
        let help = isCopied ? copiedTip ?? tip : tip
        let rest = restIcon ?? k.glyph.copy
        let tint = successColor ?? k.c.success.icon
        func copiedGlyph(_ size: Float) -> El<State> {
            Rune.icon(successIcon ?? k.glyph.check, size: size).key("icon").color(tint)
        }
        let press: TxHandler?
        switch source {
        case .deferred:
            press = didCopy
        case .text, .lazy:
            press = TxHandler { [source, binding, seconds, announces, didCopy] (state: inout State, tx: inout Tx) in
                let payload: String
                switch source {
                case .text(let value): payload = value
                case .lazy(let resolve):
                    guard let value = resolve(&state) else { return }
                    payload = value
                case .deferred: return
                }
                tx.copyText(payload)
                if let binding { state[keyPath: binding].triggerTx(seconds, &tx) }
                if announces { tx.announce(feedback, .polite) }
                didCopy?.call(&state, &tx)
            }
        }
        if showsLabel {
            var button = Button<State>(key: key, label).variant(buttonVariant)
                .controlSize(size).state(visualState)
            if let press { button = button.onPress(press) }
            button = isCopied ? button.leading(copiedGlyph(k.buttonMetrics(size).icon)) : button.icon(rest)
            if let help { button = button.help(help) }
            if let shortcutText { button = button.shortcut(shortcutText) }
            return button.build(k)
        }
        var button: IconButton<State> = isCopied
            ? .fromEl(key: key, copiedGlyph(k.iconButtonMetrics(size).icon))
            : .init(key: key, svg: rest)
        button = button.variant(glyphVariant).controlSize(size).state(visualState).label(label)
        if let press { button = button.onPress(press) }
        if let help { button = button.help(help) }
        if let shortcutText { button = button.shortcut(shortcutText) }
        return button.build(k)
    }
}
