import Foundation
import Rune
import RuneMotion

/// `enter` and `exit`: a node's presence transition, written as parts separated by spaces
/// (`crates/rune-luau/src/ui/motion.rs`).
///
/// Each part is a name and, after a colon, its amount: `"fade slide-up:24"`. `fade[:opacity]`
/// (0), `scale[:s]` (0.95), `slide-up`, `slide-down`, `slide-left` and `slide-right[:points]`
/// (8) and `blur[:sigma]` (1.5) say what the node looks like while absent;
/// `spring:<secs>[:<bounce>]` times that side of the transition (`El.transitionMotion`).
/// A slide names the way the node moves: `enter = "slide-up"` rises into place and
/// `exit = "slide-up"` rises out. `none`, alone, shows or removes the node at once, also under
/// reduced motion, which drops every other `enter` and `exit`.
internal enum LuauMotion {
    /// One side of a presence transition: how the node looks absent, and the spring that times it,
    /// or `.none`: the node shows or goes at once.
    enum Presence: Sendable, Equatable {
        case animated(effect: TransitionEffect, spring: Spring?)
        case none
    }

    /// Parses an `enter` (`exit = false`) or `exit` string.
    static func parse(_ s: String, exit: Bool) throws -> Presence {
        let prop = exit ? "exit" : "enter"
        var effect = TransitionEffect.identity
        var spring: Spring? = nil
        let parts = splitASCIIWhitespace(s)
        if parts.isEmpty {
            throw LuauRuntimeError(value: .string("\(prop) must name at least one part, such as \"fade\""))
        }
        if parts.count == 1 && parts[0] == "none" {
            return .none
        }
        if parts.contains("none") {
            throw LuauRuntimeError(value: .string("\(prop): none can't be combined with other parts, got \"\(s)\""))
        }

        for part in parts {
            let pieces = part.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let name = pieces.first ?? ""
            let args = Array(pieces.dropFirst())

            func amount(_ defaultValue: Float) throws -> Float {
                switch args.count {
                case 0:
                    return defaultValue
                case 1:
                    let a = args[0]
                    if let n = Float(a), n.isFinite {
                        return n
                    }
                    throw LuauRuntimeError(value: .string("\(prop): \(name) takes a number, got \"\(a)\""))
                default:
                    throw LuauRuntimeError(value: .string("\(prop): \(name) takes one amount, got \"\(part)\""))
                }
            }

            // Which way a slide moves the node while it is absent: an entrance starts on the far
            // side of where it is heading, an exit ends there.
            func toward(_ x: Float, _ y: Float, _ d: Float) -> Vec2 {
                let signed = exit ? d : -d
                return Vec2(x * signed, y * signed)
            }

            let partEffect: TransitionEffect
            switch name {
            case "fade":
                let amt = try amount(0.0)
                partEffect = TransitionEffect.opacity(min(max(amt, 0.0), 1.0))
            case "scale":
                let n = try amount(0.95)
                if n <= 0.0 {
                    throw LuauRuntimeError(value: .string("\(prop): scale must be above 0, got \(LuauValue.formatNumber(Double(n)))"))
                }
                partEffect = TransitionEffect.scale(n)
            case "blur":
                partEffect = TransitionEffect.blur(max(0.0, try amount(1.5)))
            case "slide-up":
                partEffect = TransitionEffect(pointOffset: toward(0.0, -1.0, try amount(8.0)))
            case "slide-down":
                partEffect = TransitionEffect(pointOffset: toward(0.0, 1.0, try amount(8.0)))
            case "slide-left":
                partEffect = TransitionEffect(pointOffset: toward(-1.0, 0.0, try amount(8.0)))
            case "slide-right":
                partEffect = TransitionEffect(pointOffset: toward(1.0, 0.0, try amount(8.0)))
            case "spring":
                spring = try parseSpring(prop: prop, part: part, args: args)
                continue
            default:
                throw LuauRuntimeError(
                    value: .string("\(prop): unknown part \"\(name)\" (fade, scale, blur, slide-up, slide-down, slide-left, slide-right, spring, or none alone)")
                )
            }
            effect = effect.combined(with: partEffect)
        }
        return .animated(effect: effect, spring: spring)
    }

    /// `spring:<secs>[:<bounce>]`: a positive duration under 10 000 seconds, a bounce in (-1, 1).
    private static func parseSpring(prop: String, part: String, args: [String]) throws -> Spring {
        func parseFinite(_ s: String) -> Float? {
            guard !s.isEmpty, let n = Float(s), n.isFinite else { return nil }
            return n
        }
        let secs: Float?
        let bounce: Float?
        switch args.count {
        case 1:
            secs = parseFinite(args[0])
            bounce = 0.0
        case 2:
            secs = parseFinite(args[0])
            bounce = parseFinite(args[1])
        default:
            secs = nil
            bounce = nil
        }
        if let d = secs, let b = bounce, d > 0.0 && d < 1e4 && b > -1.0 && b < 1.0 {
            return Spring(duration: d, bounce: b)
        }
        throw LuauRuntimeError(
            value: .string("\(prop): \"\(part)\" must be spring:<secs>[:<bounce>], with secs above 0 and bounce between -1 and 1")
        )
    }

    /// Puts `enter` and `exit` on `el`. A side that isn't given fades on its default spring. Under
    /// reduced motion only `.none` holds: the rest is dropped for Rune's own reduced transitions.
    static func apply<State>(
        _ el: El<State>,
        enter rawEnter: Presence?,
        exit rawExit: Presence?,
        reduced: Bool
    ) -> El<State> {
        func keep(_ p: Presence?) -> Presence? {
            guard let p else { return nil }
            return (!reduced || p == .none) ? p : nil
        }
        if rawEnter == nil && rawExit == nil {
            return el
        }
        let enter = keep(rawEnter)
        let exit = keep(rawExit)
        if enter == nil && exit == nil {
            // Reduced motion dropped every authored non-`none` transition: fall back to Rune's
            // default opacity cross-fade (upstream `commit/apply.rs:289` uses `Transition::opacity()`
            // when `El.transition` is unset, whereas Swift `Runtime` snaps `nil` transitions).
            return el.transition(.opacity)
        }
        let base = Transition.opacity

        func side(_ p: Presence?, absent: TransitionEffect) -> (TransitionEffect, Anim<Float>?) {
            switch p {
            case nil:
                return (absent, nil)
            case .some(.none):
                return (.identity, .instant)
            case .some(.animated(let effect, let spring)):
                return (effect, spring.map { .spring($0) })
            }
        }

        let (insertion, enterAnim) = side(enter, absent: base.insertion)
        let (removal, exitAnim) = side(exit, absent: base.removal)
        let out = el.transition(
            Transition(
                insertion: insertion,
                removal: removal,
                popLayout: base.popLayout,
                springs: base.springs
            )
        )
        if enterAnim == nil && exitAnim == nil {
            return out
        }
        return out.transitionMotion(
            enterAnim ?? .spring(base.springs.enter),
            exitAnim ?? .spring(base.springs.exit)
        )
    }

    private static func splitASCIIWhitespace(_ s: String) -> [String] {
        var result: [String] = []
        var start: String.Index? = nil
        var idx = s.startIndex
        while idx < s.endIndex {
            let ch = s[idx]
            let isWS = ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "\u{000C}"
            if isWS {
                if let st = start {
                    result.append(String(s[st..<idx]))
                    start = nil
                }
            } else if start == nil {
                start = idx
            }
            idx = s.index(after: idx)
        }
        if let st = start {
            result.append(String(s[st..<s.endIndex]))
        }
        return result
    }
}
