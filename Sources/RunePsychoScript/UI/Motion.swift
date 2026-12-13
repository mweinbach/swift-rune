// rune-psychoscript/src/ui/motion.rs and ui/effects.rs
import Foundation
import Rune

enum ScriptPresence {
    case off
    case animated(TransitionEffect, Spring?)

    static func parse(_ source: String, exit: Bool) throws -> Self {
        let prop = exit ? "exit" : "enter"
        let parts = source.split { $0.isASCII && $0.isWhitespace }
        guard !parts.isEmpty else {
            throw JsError.runtime("\(prop) must name at least one part, such as \"fade\"")
        }
        if parts == ["none"] { return .off }
        guard !parts.contains("none") else {
            throw JsError.runtime("\(prop): none can't be combined with other parts, got \(String(reflecting: source))")
        }
        var effect = TransitionEffect.identity
        var spring: Spring?
        for part in parts {
            let args = part.split(separator: ":", omittingEmptySubsequences: false)
            let name = args[0]
            func amount(_ fallback: Float) throws -> Float {
                if args.count == 1 { return fallback }
                guard args.count == 2 else { throw JsError.runtime("\(prop): \(name) takes one amount, got \"\(part)\"") }
                guard let n = Float(args[1]), n.isFinite else {
                    throw JsError.runtime("\(prop): \(name) takes a number, got \"\(args[1])\"")
                }
                return n
            }
            let next: TransitionEffect
            switch name {
            case "fade": next = try .opacity(min(1, max(0, amount(0))))
            case "scale":
                let n = try amount(0.95)
                guard n > 0 else { throw JsError.runtime("\(prop): scale must be above 0, got \(n)") }
                next = .scale(n)
            case "blur": next = try .blur(max(0, amount(1.5)))
            case "slide-up", "slide-down", "slide-left", "slide-right":
                let d = try amount(8) * (exit ? 1 : -1)
                let x = name == "slide-left" ? -d : name == "slide-right" ? d : 0
                let y = name == "slide-up" ? -d : name == "slide-down" ? d : 0
                next = TransitionEffect(pointOffset: Vec2(x, y))
            case "spring":
                let bounce = args.count == 3 ? Float(args[2]) : 0
                guard (2...3).contains(args.count), let d = Float(args[1]), d > 0, d < 1e4,
                      let b = bounce, b > -1, b < 1 else {
                    throw JsError.runtime("\(prop): \"\(part)\" must be spring:<secs>[:<bounce>], with secs above 0 and bounce between -1 and 1")
                }
                spring = Spring(duration: d, bounce: b)
                continue
            default:
                throw JsError.runtime("\(prop): unknown part \"\(name)\" (fade, scale, blur, slide-up, slide-down, slide-left, slide-right, spring, or none alone)")
            }
            effect = effect.combined(with: next)
        }
        return .animated(effect, spring)
    }

    static func apply<State>(_ e: El<State>, enter: Self?, exit: Self?, reduced: Bool) -> El<State> {
        func side(_ presence: Self?) -> (TransitionEffect, Anim<Float>?)? {
            switch presence {
            case .off: return (.identity, .instant)
            case let .animated(effect, spring) where !reduced:
                return (effect, spring.map { .spring($0) })
            default: return nil
            }
        }
        let base = Transition.opacity
        let insertion = side(enter)
        let removal = side(exit)
        if insertion == nil && removal == nil { return e }
        let node = e.transition(Transition(insertion: insertion?.0 ?? base.insertion,
                                           removal: removal?.0 ?? base.removal, springs: base.springs))
        guard insertion?.1 != nil || removal?.1 != nil else { return node }
        return node.transitionMotion(insertion?.1 ?? .spring(base.springs.enter),
                                     removal?.1 ?? .spring(base.springs.exit))
    }
}

extension ScriptValue {
    func hoverAnimation() throws -> Anim<Float>? {
        switch ctx.asStr(raw) {
        case "instant": return .instant
        case "default": return nil
        default: break
        }
        guard let n = raw.asF64 else { throw expected("default, instant or seconds") }
        guard (0...60).contains(n) else {
            throw JsError.runtime("hoverTransition must be between 0 and 60 seconds, got \(scriptNumber(n))")
        }
        return n == 0 ? .instant : .tween(duration: Float(n), easing: .ease)
    }

    func bounce() throws -> Spring? {
        if let b = raw.asBool { return b ? .bouncy : nil }
        guard let n = raw.asF64 else { throw expected("a boolean or number") }
        guard (0..<1).contains(n) else {
            throw JsError.runtime("bounce must be at least 0 and below 1, got \(scriptNumber(n))")
        }
        return Spring(duration: 0.5, bounce: Float(n))
    }

    func loop() throws -> LoopSpec {
        let s = try string()
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        let nums = try parts.dropFirst().map { value -> Double in
            guard let n = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw JsError.runtime("loop \"\(s)\": \"\(value)\" is not a number")
            }
            return n
        }
        func period() throws -> Double {
            guard let n = nums.first, n.isFinite, n > 0 else {
                throw JsError.runtime("loop \"\(s)\": the period must be positive seconds")
            }
            return n
        }
        func distance(_ d: Double) throws -> Float {
            guard Float(d).isFinite else { throw JsError.runtime("loop \"\(s)\": \(scriptNumber(d)) is not finite") }
            return Float(d)
        }
        switch (parts.first, nums.count) {
        case ("spin", 1): return try .rotation(period: period())
        case ("slide", 3):
            return try .slide(period: period(), from: .zero, to: Vec2(distance(nums[1]), distance(nums[2])))
        case ("blink", 2):
            guard (0...1).contains(nums[1]) else { throw JsError.runtime("loop \"\(s)\": low must be between 0 and 1") }
            return try .opacity(period: period(), low: Float(nums[1]), high: 1)
        default:
            throw JsError.runtime("loop must be \"spin:<s>\", \"slide:<s>:<dx>:<dy>\" or \"blink:<s>:<low>\", got \"\(s)\"")
        }
    }
}

struct ScriptGradient {
    var colors: [Color] = []
    var angle: Float = 180
    var radial: Float?
    var center = Vec2(0.5, 0.5)

    mutating func read(_ value: ScriptValue, _ env: ScriptEnvironment) throws {
        let ctx = value.ctx
        guard let n = ctx.arrayLen(value.raw) else { throw value.expected("an object or array") }
        guard (2...16).contains(n) else { throw JsError.runtime("gradient takes 2 to 16 colours, got \(n)") }
        colors = try (0..<n).map { i in
            try ScriptValue(ctx, "gradient[\(i)]", ctx.tryArrayGet(value.raw, i)).color(env)
        }
    }
    func apply<State>(_ e: El<State>) -> El<State> {
        guard colors.count > 1 else { return e }
        let last = Float(colors.count - 1)
        let stops = colors.enumerated().map { GradientStop($1, at: Float($0) / last) }
        if let radial { return e.radialGradient(center: center, radius: .pixels(radial), stops: stops) }
        return e.linearGradient(angle: angle * .pi / 180, stops: stops)
    }
}
