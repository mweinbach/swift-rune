import Testing
@testable import Rune

/// The same forty-row document and phase checks as the virtual selection
/// walk, with a separate reference model for pointer position and edge speed.
@Suite("Drag selection through the edges of a virtual list")
struct SelectionEdgeWalkTests {
    private typealias Fixture = SelectionPhaseVirtualWalk
    enum Seed: CaseIterable { case none, char, word, paragraph, offscreen, atEnd }
    private enum Spot { case start, end, below, above
        var point: Vec2 {
            switch self {
            case .start: Vec2(2, 20)
            case .end: Vec2(296, 100)
            case .below: Vec2(150, 420)
            case .above: Vec2(150, -300)
            }
        }

        func under(_ offset: Double) -> (Int, Int) {
            switch self {
            case .start: (Int((offset + 20) / 40), 0)
            case .end: (Int((offset + 100) / 40), 6)
            case .below: (Int(((offset + 120) / 40).rounded(.up)) - 1, 6)
            case .above: (Int(offset / 40), 0)
            }
        }
    }

    private enum Step: CaseIterable {
        case below, above, end, tick, drain, up, escape, lost
    }

    private final class EdgeWalk {
        let fixture = Fixture.Walk()
        var rt: Runtime<Int> { fixture.rt }
        var at: Spot = .start
        var offset: Double = 0
        var frames = 0
        var direction: Double {
            guard fixture.dev.dragging else { return 0 }
            if at == .above && offset > 0 { return -1 }
            if at == .below && offset < 1480 { return 1 }
            return 0
        }

        func reset(_ seed: Seed) -> String? {
            rt.cancelPointer(at: fixture.clock)
            rt.selectionState = RuntimeSelectionState()
            rt.syncSelectionPins()
            rt.wakeDeadlines = []
            rt.nextWakeDeadline = nil
            if rt.scrollOffset64(forKey: "scroll").y != 0 { fixture.scroll(top: true) }
            fixture.clock = 0
            fixture.dev = Fixture.Dev(list: fixture.list)
            at = seed == .atEnd ? .end : .start
            offset = 0
            if seed == .atEnd {
                fixture.scroll(top: false)
                offset = 1480
            }
            let count = seed == .none ? 0 : seed == .paragraph ? 3 : seed == .word ? 2 : 1
            for press in 0..<count {
                rt.pointerMove(to: at.point, at: 0)
                rt.pointerDown(at: at.point, at: 0)
                fixture.dev.down(at == .end ? .loEnd : .hiStart, top: offset == 0)
                #if os(Windows)
                if fixture.dev.unit == .word, fixture.dev.origin == (0, 3) {
                    fixture.dev.origin = (0, 4)
                    fixture.dev.focus = 4
                }
                #endif
                if press + 1 < count {
                    rt.pointerUp(at: at.point, at: 0)
                    fixture.dev.dragging = false
                }
            }
            if seed == .offscreen {
                fixture.scroll(top: false)
                offset = 1480
                if rt.virtualLists[fixture.list]?.lastMountedRange.contains(0) == true {
                    return "row 0 still mounted at the end"
                }
            }
            return check(framed: false)
        }

        private func drag() {
            var dev = fixture.dev
            guard dev.dragging, let path = dev.path else { return }
            let home = Fixture.rowOf(path)
            let (row, atByte) = at.under(offset)
            let target = Fixture.unitAt(atByte, dev.unit)
            if row == home {
                (dev.anchor, dev.focus) = Fixture.extend(dev.origin, target)
                dev.far = nil
            } else {
                dev.anchor = row > home ? dev.origin.0 : dev.origin.1
                dev.focus = row > home ? target.1 : target.0
                dev.far = (dev.path(row), Fixture.content(row))
            }
            fixture.dev = dev
        }

        private func tick() {
            frames += 1
            fixture.clock += 1.0 / 60
            _ = rt.frame(at: fixture.clock)
            if direction != 0 {
                offset = min(1480, max(0, offset + direction * 3010.0 / 60))
                if offset < 1e-3 { offset = 0 }
                if 1480 - offset < 1e-3 { offset = 1480 }
                drag()
            }
        }

        func play(_ step: Step) -> String? {
            let before = frames
            switch step {
            case .above, .below, .end:
                at = step == .above ? .above : step == .below ? .below : .end
                rt.pointerMove(to: at.point, at: fixture.clock)
                drag()
            case .tick: tick()
            case .drain:
                for _ in 0..<100 {
                    if direction == 0 { break }
                    tick()
                }
            case .up:
                rt.pointerUp(at: at.point, at: fixture.clock)
                drag()
                fixture.dev.dragging = false
            case .escape:
                _ = rt.keyDown(KeyEvent(key: .escape, mods: .none), at: fixture.clock)
                fixture.dev.dragging = false
            case .lost:
                rt.cancelPointer(at: fixture.clock)
                fixture.dev.dragging = false
            }
            return check(framed: frames != before)
        }

        private func check(framed: Bool) -> String? {
            let actual = rt.scrollOffset64(forKey: "scroll").y
            guard abs(actual - offset) < 1e-6 else { return "offset \(actual), expected \(offset)" }
            guard rt.hasActiveSelectableEdgeScroll == (direction != 0) else {
                return "edge \(rt.selectionState.edgeScroll), direction \(direction)"
            }
            if framed {
                let wake = rt.nextSelectableEdgeScrollWakeDeadline(after: fixture.clock)
                if (wake != nil) != (direction != 0) { return "wake \(String(describing: wake)), direction \(direction)" }
            }
            return fixture.compare(.up)
        }
    }

    private func exercise(_ walk: EdgeWalk, seed: Seed, sequence: [Step]) -> String? {
        if let mismatch = walk.reset(seed) { return "\(seed) on reset: \(mismatch)" }
        for (index, step) in sequence.enumerated() {
            if let mismatch = walk.play(step) { return "\(seed) \(sequence.prefix(index + 1)): \(mismatch)" }
        }
        return nil
    }

    @Test(arguments: Seed.allCases)
    func boundsAndMixedDirectionChanges(_ seed: Seed) {
        let walk = EdgeWalk()
        for sequence: [Step] in [[.below, .tick, .above, .up], [.above, .drain, .end, .escape],
                                 [.below, .drain, .above, .drain], [.tick, .below, .lost, .tick]] {
            if let mismatch = exercise(walk, seed: seed, sequence: sequence) {
                Issue.record(Comment(rawValue: mismatch))
                return
            }
        }
    }

    @Test(arguments: Seed.allCases)
    func everySequenceThroughFourEvents(_ seed: Seed) {
        let walk = EdgeWalk()
        let alphabet = Step.allCases
        var visited = 0
        func visit(_ sequence: [Step]) -> String? {
            visited += 1
            if let mismatch = exercise(walk, seed: seed, sequence: sequence) { return mismatch }
            if sequence.count < 4 {
                for letter in alphabet {
                    if let mismatch = visit(sequence + [letter]) { return mismatch }
                }
            }
            return nil
        }
        for step in alphabet {
            if let mismatch = visit([step]) {
                Issue.record(Comment(rawValue: mismatch))
                return
            }
        }
        #expect(visited == 4680)
    }
}
