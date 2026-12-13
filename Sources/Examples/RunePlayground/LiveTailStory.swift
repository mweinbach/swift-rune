import Rune

/// A delayed arrival joins an already visible, bottom-pinned virtual stack.
public struct LiveTailDemo: Sendable {
    fileprivate enum AutoMount: Sendable {
        case unscheduled
        case waiting(Double)
        case done
    }

    public fileprivate(set) var commands = 0
    fileprivate var auto: AutoMount = .unscheduled

    public init() {}

    fileprivate mutating func poll(_ tx: inout Tx) -> Bool {
        let now = tx.t()
        switch auto {
        case .done:
            return false
        case .unscheduled:
            auto = .waiting(now + 0.30)
            tx.wakeAfter(0.30)
            return false
        case .waiting(let due) where now < due:
            tx.wakeAfter(due - now)
            return false
        case .waiting:
            commands = 1
            auto = .done
            tx.growVisibleTail("timeline")
            return true
        }
    }

    fileprivate func key(_ index: Int) -> String {
        switch index {
        case 0: return "prompt"
        case 1: return "thought"
        case ..<(2 + commands): return "cmd-\(index - 1)"
        default: return "thinking"
        }
    }
}

public func liveTailStory() -> Story<LiveTailDemo> {
    Story(path: "Lists/Live tail growth", LiveTailDemo.init, liveTailView)
        .pollTx { state, _, tx in state.poll(&tx) }
        .trigger("r", "Replay timer mount") { _, _ in }
        .trigger("a", "Mount another command row") { state, play in
            state.commands = min(4, state.commands + 1)
            state.auto = .done
            play.growVisibleTail("timeline")
        }
        .variant("Auto mount") { _ in }
        .variant("Settled") { state in
            state.commands = 1
            state.auto = .done
        }
}

public func liveTailView(_ state: LiveTailDemo, _ cx: inout Cx<LiveTailDemo>) -> El<LiveTailDemo> {
    let theme = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let muted = theme.textSecondary
    let body = TextStyle(size: 13.5, weight: 450)
    let trace = TextStyle(size: 13, weight: 500)

    func buildRow(_ state: LiveTailDemo, _ index: Int) -> El<LiveTailDemo> {
        switch index {
        case 0:
            return col().wFull().pb(12).child(
                col().wFull().px(12).py(9).rounded(Tok.Radius.md).bg(theme.controlTrack)
                    .child(text("Run the targeted soft-edge suite and verify the live tail.")
                        .font(body).color(theme.text).wFull().wrap(.wrap))
            )
        case 1:
            return col().wFull().pb(10).gap(6)
                .child(text("Thought for 4s").font(trace).color(muted))
                .child(text("Checking inherited fade origins across nested odometer wheels before executing the test command.")
                    .font(body).color(theme.text).wFull().wrap(.wrap))
        case ..<(2 + state.commands):
            let count = index - 1
            let digit: El<LiveTailDemo> = row().key("digit-wheel").h(19).centerY()
                .clipFadeLinear(top: 1.5, bottom: 1.5)
                .child(text(String(count)).font(trace).color(muted))
            return row().wFull().h(31).pt(4).pb(8).gap(4).centerY()
                .foldGlide(Spring(duration: 0.26)).foldFeather(10)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                .child(el().square(6).rounded(3).bg(accent))
                .child(text("Ran").font(trace).color(muted))
                .child(digit)
                .child(text(count == 1 ? "command" : "commands").font(trace).color(muted))
        default:
            return row().wFull().h(28).pt(2).gap(6).centerY()
                .child(el().square(6).rounded(3).bg(muted).opacity(0.6))
                .child(text("Thinking…").font(trace).color(muted))
        }
    }

    let timeline: El<LiveTailDemo> = col().key("timeline").wFull().px(18).py(14)
        .growth()
        .virtualRows(count: 3 + state.commands, estimatedRowHeight: 32,
                     key: { $0.key($1) }, build: buildRow)
    let scroll: El<LiveTailDemo> = col().key("live-tail-scroll").wFull().hFull()
        .scroll(.stickBottom())
        .child(timeline)
    let card: El<LiveTailDemo> = col().key("live-tail-card").w(460).h(260)
        .rounded(Tok.Radius.lg)
        .bg(theme.card)
        .outline(width: 1, offset: 0, color: theme.cardBorder)
        .child(scroll)
    return col().wFull().hFull().center().p(16).child(card)
}
