import Testing
@testable import Rune

@Suite("Visibility-aware live publication")
struct LiveWakeInterleavingTests {
    private enum Step {
        case publish, deliver, hide, hid, show, shown, take
    }

    /// Each schedule runs synchronously, pausing writers immediately after
    /// the atomic flag change. No scheduler sleeps or timing assumptions.
    private final class Observer: @unchecked Sendable {
        var visible = true
        var callbacks = 0
        var hiddenCallbacks = 0

        func fire() {
            callbacks += 1
            if !visible { hiddenCallbacks += 1 }
        }
    }

    @Test func callbacksAreDueExactlyForVisiblePendingWork() {
        let publish: [Step] = [.publish, .deliver]
        let hide: [Step] = [.hide, .hid]
        let show: [Step] = [.show, .shown]
        let plans = [[publish, hide + show], [publish, publish, hide + show],
                     [publish, show], [publish, hide], [publish, publish, show]]
        var checked = 0
        for plan in plans {
            var at = Array(repeating: 0, count: plan.count)
            var path: [(Int, Step)] = []
            func visit(_ takes: Int) {
                if plan.indices.allSatisfy({ at[$0] == plan[$0].count }) {
                    for start in [true, false] {
                        checked += 1
                        check(path, visible: start, programs: plan.count)
                    }
                    return
                }
                if takes > 0 {
                    path.append((0, .take))
                    visit(takes - 1)
                    path.removeLast()
                }
                for i in plan.indices where at[i] < plan[i].count {
                    path.append((i, plan[i][at[i]]))
                    at[i] += 1
                    visit(takes)
                    at[i] -= 1
                    path.removeLast()
                }
            }
            visit(2)
        }
        #expect(checked == 44_040)
    }

    private func check(_ path: [(Int, Step)], visible initiallyVisible: Bool, programs: Int) {
        let monitor = Observer()
        monitor.visible = initiallyVisible
        let wake = LiveWake { monitor.fire() }
        wake.visible(initiallyVisible)
        var visible = initiallyVisible
        var pending = false
        var expected = 0
        var firedBeforeStretch = 0
        var owed = Array(repeating: false, count: programs)
        var held = Array<UInt8?>(repeating: nil, count: programs)
        for (i, step) in path {
            switch step {
            case .publish:
                owed[i] = !pending && visible
                pending = true
                held[i] = wake.setPending()
            case .deliver:
                if owed[i] && visible { expected += 1 }
                wake.wakeAfterPublish(held[i]!)
                held[i] = nil
            case .hide:
                visible = false
                monitor.visible = false
                held[i] = wake.setVisible(false)
            case .hid:
                wake.wakeAfterVisibility(false, held[i]!)
                held[i] = nil
            case .show:
                owed[i] = !visible && pending
                visible = true
                monitor.visible = true
                held[i] = wake.setVisible(true)
            case .shown:
                if owed[i] { expected += 1 }
                wake.wakeAfterVisibility(true, held[i]!)
                held[i] = nil
            case .take:
                let expectedTake = visible && pending
                if visible { pending = false }
                if wake.takeVisible() != expectedTake {
                    Issue.record("Wrong take in \(path)")
                    return
                }
            }
            #if DEBUG
            if wake.probe != (visible, pending) {
                Issue.record("Wrong state after \(step) in \(path)")
                return
            }
            #endif
            if monitor.callbacks != expected || monitor.hiddenCallbacks != 0 ||
                wake.isVisiblePending != (visible && pending) {
                Issue.record("Wrong wake after \(step) in \(path), visible initially \(initiallyVisible)")
                return
            }
            if !visible || !pending { firedBeforeStretch = monitor.callbacks }
            if held.allSatisfy({ $0 == nil }), visible, pending, monitor.callbacks <= firedBeforeStretch {
                Issue.record("Lost pending work after \(step) in \(path)")
                return
            }
        }
    }

    @Test func replacedCaptureMayReenterTheWake() {
        final class PublishOnDrop: @unchecked Sendable {
            weak var wake: LiveWake?
            deinit { wake?.notify() }
        }
        let monitor = Observer()
        let wake = LiveWake {}
        do {
            let capture = PublishOnDrop()
            capture.wake = wake
            wake.replaceCallback(dirty: false) { _ = capture.wake }
        }
        wake.replaceCallback(dirty: false) { monitor.fire() }
        #expect(monitor.callbacks == 1)
        #expect(wake.takeVisible())
        #expect(!wake.takeVisible())
    }
}
