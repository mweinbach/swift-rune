import Rune
import RuneMotion

/// A decorative placeholder for loading content, sized as a single bar, avatar, or stack of lines.
public struct Skeleton<State> {
    private var fixedWidth: Float?
    private var barHeight: Float = 14
    private var barRadius: Float?
    private var fill: Color?
    private var count: Int?
    private var rate = AnimRate.iconDefault

    public init() {}

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func width(_ value: Float) -> Self { with { $0.fixedWidth = kitNonNeg(value) } }
    public func height(_ value: Float) -> Self { with { $0.barHeight = kitNonNeg(value) } }
    public func size(_ width: Float, _ height: Float) -> Self { self.width(width).height(height) }
    public func circle(_ diameter: Float) -> Self {
        let d = kitNonNeg(diameter)
        return size(d, d).radius(d / 2).with { $0.count = nil }
    }
    public func radius(_ radius: Float) -> Self { with { $0.barRadius = kitNonNeg(radius) } }
    public func color(_ color: Color) -> Self { with { $0.fill = color } }
    public func lines(_ count: Int) -> Self { with { $0.count = max(0, count) } }
    public func fps(_ fps: Float) -> Self { with { $0.rate = .fromFps(fps) } }

    public func build(_ k: Kit) -> El<State> {
        let cycle = Cycle(period: 2, stops: skeletonPulseStops, still: 1, fps: rate.fps)
        let color = fill ?? k.c.surfaceBase
        let radius = barRadius ?? k.radius.sm
        func sized(_ node: El<State>) -> El<State> {
            fixedWidth.map { node.w($0) } ?? node.wFull()
        }
        func bar(_ node: El<State>) -> El<State> {
            node.h(barHeight).rounded(radius).bg(color).a11yHidden().cycle(cycle)
        }
        guard let count else { return bar(sized(el())) }
        var stack = sized(col().gap(8).a11yHidden())
        for index in 0..<count {
            let line: El<State> = el().key("line-\(index)")
            stack = stack.child(bar(index + 1 == count && count > 1 ? line.wFrac(0.6) : line.wFull()))
        }
        return stack
    }
}

// One cosine pulse, shared by all placeholders and sampled on the same logical clock.
private let skeletonPulseStops: [(Float, Float)] = [
    (0, 1), (0.0625, 0.981), (0.125, 0.927), (0.1875, 0.846),
    (0.25, 0.75), (0.3125, 0.654), (0.375, 0.573), (0.4375, 0.519),
    (0.5, 0.5), (0.5625, 0.519), (0.625, 0.573), (0.6875, 0.654),
    (0.75, 0.75), (0.8125, 0.846), (0.875, 0.927), (0.9375, 0.981), (1, 1),
]
