import Testing
@testable import Rune

@Suite("Fixed bottom distance observers")
struct ScrollTailGapTests {
    private struct State {
        enum Mode { case fixed, always, viewport, erased }
        var mode: Mode = .fixed
        var margin: Float = 120
        var height: Float = 2400
        var sticky = true
        var rebuild = false
        var reports: [Bool] = []

        mutating func report(_ far: Bool) -> Bool {
            reports.append(far)
            return rebuild
        }
    }

    private func frames(_ rt: Runtime<State>, _ count: Int = 3) {
        for _ in 0..<count { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
    }

    private func setup(_ initial: State = State()) -> Runtime<State> {
        let rt = Runtime<State>(state: initial, viewport: Vec2(200, 800)) { state, _ in
            let base: El<State> = col().key("scroll").size(200, 800).scrollY(stickBottom: state.sticky)
                .child(El<State>().key("body").wFull().h(state.height))
            switch state.mode {
            case .fixed:
                return base.onScrollTailGapIf(state.margin) { $0.report($1) }
            case .always:
                return base.onScrollTailGap(state.margin) { $0.reports.append($1) }
            case .viewport:
                return base.onScrollTailGap(1) { _, _ in Issue.record("Prior observer fired") }
                    .onFarFromBottomIf(state.margin) { $0.report($1) }
            case .erased:
                return base.onFarFromBottom(5) { _, _ in Issue.record("Prior observer fired") }
                    .onScrollTailGapHandler(state.margin, .new { (s: inout State, value) in s.report(value) })
            }
        }
        _ = rt.frame(at: 0)
        frames(rt, 1)
        return rt
    }

    private func scroll(_ rt: Runtime<State>, gap: Float) {
        let y = max(0, rt.state.height - 800 - gap)
        rt.updateIf { _, tx in
            tx.scrollToY("scroll", y)
            return false
        }
        frames(rt)
    }

    @Test func fixedThresholdIsStrictAndCanSuppressAllRebuilds() {
        for mode: State.Mode in [.fixed, .erased] {
            let rt = setup(State(mode: mode))
            #expect(rt.state.reports == [false])
            #expect(rt.commitCount == 1)
            scroll(rt, gap: 100)
            scroll(rt, gap: 120)
            #expect(rt.state.reports == [false])
            scroll(rt, gap: 121)
            #expect(rt.state.reports == [false, true])
            frames(rt, 20)
            #expect(rt.state.reports == [false, true])
            scroll(rt, gap: 80)
            #expect(rt.state.reports == [false, true, false])
            #expect(rt.commitCount == 1)
        }
    }

    @Test func viewportUsesHeightAndLastObserverWins() {
        let rt = setup(State(mode: .viewport))
        scroll(rt, gap: 150)
        scroll(rt, gap: 700)
        #expect(rt.state.reports == [false])
        scroll(rt, gap: 850)
        #expect(rt.state.reports == [false, true])
    }

    @Test func unconditionalVariantCommitsOnlyOnTransitions() {
        let rt = setup(State(mode: .always, margin: 100))
        let count = rt.commitCount
        scroll(rt, gap: 50)
        #expect(rt.commitCount == count)
        scroll(rt, gap: 150)
        #expect(rt.commitCount == count + 1)
        scroll(rt, gap: 300)
        #expect(rt.commitCount == count + 1)
        scroll(rt, gap: 40)
        #expect(rt.state.reports == [false, true, false])
        #expect(rt.commitCount == count + 2)
    }

    @Test func stationaryViewportReevaluatesBasisAndMargin() {
        let rt = setup(State(mode: .viewport, rebuild: true))
        scroll(rt, gap: 200)
        #expect(rt.state.reports == [false])
        rt.update { s, _ in s.mode = .fixed }
        frames(rt)
        #expect(rt.state.reports == [false, true])
        rt.update { s, _ in s.margin = 250 }
        frames(rt)
        #expect(rt.state.reports == [false, true, false])
    }

    @Test func fittingContentAndClampedMargins() {
        for margin: Float in [0, -25, .nan] {
            let fitting = setup(State(margin: margin, height: 400))
            #expect(fitting.state.reports == [false])
            let rt = setup(State(margin: margin, height: 1200))
            #expect(rt.state.reports == [false])
            scroll(rt, gap: 1)
            #expect(rt.state.reports == [false, true])
        }
    }

    @Test func contentGrowthReportsEvenWithoutScrollInput() {
        let rt = setup(State(height: 1600, sticky: false))
        scroll(rt, gap: 0)
        #expect(rt.state.reports.last == false)
        let count = rt.state.reports.count
        rt.update { s, tx in
            s.height = 1800
            tx.instant()
        }
        frames(rt)
        #expect(Array(rt.state.reports.dropFirst(count)) == [true])
    }
}
