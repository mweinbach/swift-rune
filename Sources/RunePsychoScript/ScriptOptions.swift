// rune-psychoscript/src/options.rs
import Rune

public typealias Palette = (_ name: String, _ dark: Bool) -> Color?
public typealias Shadows = (_ name: String, _ dark: Bool) -> [Shadow]?

public func defaultPalette() -> Palette {
    let light = Tok.theme(dark: false)
    let dark = Tok.theme(dark: true)
    return { token, isDark in
        let theme = isDark ? dark : light
        return switch token {
        case "bg": theme.bg
        case "card": theme.card
        case "card-border": theme.cardBorder
        case "text": theme.text
        case "text-secondary": theme.textSecondary
        case "separator": theme.separator
        case "hover": theme.hover
        case "press": theme.press
        case "control-off": theme.controlOff
        case "control-track": theme.controlTrack
        case "indicator": theme.indicator
        default: nil
        }
    }
}

public struct Reload: Sendable, Equatable {
    public var compile: Duration
    public var swap: Duration
    public init(compile: Duration = .zero, swap: Duration = .zero) {
        self.compile = compile
        self.swap = swap
    }
}
public struct Metrics: Sendable, Equatable {
    public internal(set) var vmCalls: UInt64 = 0
    public internal(set) var vmTime: Duration = .zero
    public internal(set) var renders: UInt64 = 0
    public internal(set) var rows: UInt64 = 0
    public internal(set) var reloads: UInt64 = 0
    public internal(set) var lastReload: Reload?
    public init() {}
}

extension Duration {
    var scriptSeconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}

/// VM callbacks are synchronous and thread-confined, like the script they
/// configure. Use a Completer to return values across thread boundaries.
public struct ScriptOptions {
    public typealias AroundWrite = (inout Any, inout Tx?, (inout Tx?) -> Void) -> Void
    public typealias AroundRead = (Any, () -> Void) -> Void
    public var palette: Palette = defaultPalette()
    public var shadows: Shadows?
    public var setup: ((Host) throws -> Void)?
    public var start: ((HostCtx, Val, UInt64) throws -> Void)?
    public var around: AroundWrite?
    public var aroundRead: AroundRead?
    public var eventRouter: EventRouter?
    public var nodes: [HostNode] = []
    public var timeLimit: Duration = .milliseconds(250)
    public var memoryLimit: Int = 64 << 20
    public var completionLimits = CompletionLimits.default
    public var onLog: ((LogLevel, String) -> Void)?
    public var baseTextStyle = TextStyle(size: 13, weight: 400)
    public var weights: [Float] = [400, 500, 600, 700]
    public var strictProps = _isDebugAssertConfiguration()
    public var ui = true
    public init() {}

    private func updating(_ change: (inout Self) -> Void) -> Self {
        var next = self
        change(&next)
        return next
    }
    public func palette(_ p: @escaping Palette) -> Self { updating { $0.palette = p } }
    public func shadows(_ s: @escaping Shadows) -> Self { updating { $0.shadows = s } }
    public func setup(_ f: @escaping (Host) throws -> Void) -> Self { updating { $0.setup = f } }
    public func start(_ f: @escaping (HostCtx, Val, UInt64) throws -> Void) -> Self { updating { $0.start = f } }
    public func around(_ f: @escaping AroundWrite) -> Self { updating { $0.around = f } }
    public func aroundRead(_ f: @escaping AroundRead) -> Self { updating { $0.aroundRead = f } }
    public func eventRouter(_ f: @escaping EventRouter) -> Self { updating { $0.eventRouter = f } }
    public func node(_ node: HostNode) -> Self { updating { $0.nodes.append(node) } }
    public func text(_ base: TextStyle, weights: [Float] = [400, 500, 600, 700]) -> Self {
        updating {
            $0.baseTextStyle = base
            if weights.count == 4 { $0.weights = weights }
        }
    }
    public func timeLimit(_ limit: Duration) -> Self { updating { $0.timeLimit = limit } }
    public func memoryLimit(_ bytes: Int) -> Self { updating { $0.memoryLimit = bytes } }
    public func completionLimits(_ limits: CompletionLimits) -> Self { updating { $0.completionLimits = limits } }
    public func onLog(_ log: @escaping (LogLevel, String) -> Void) -> Self { updating { $0.onLog = log } }
    public func strictProps(_ strict: Bool) -> Self { updating { $0.strictProps = strict } }
    public func withUI(_ enabled: Bool) -> Self { updating { $0.ui = enabled } }
    var limits: ScriptLimits {
        .init(timeLimit: max(0.001, timeLimit.scriptSeconds), memoryLimit: max(1, memoryLimit))
    }
}
