import Testing
import RuneMotion
@testable import Rune

@Suite("Haptic requests at runtime and window presentation")
struct WindowHapticTests {
    @Test func requestsKeepTransactionOrderAndDrainExactlyOnce() {
        let rt = Runtime(state: 0, viewport: Vec2(50, 50)) { _, _ in
            el().size(20, 20).onPress { count, tx in
                count += 1
                for _ in 0..<10 { tx.haptic(.impact(.medium)) }
            }.onAnyPress { _, _, _, tx in tx.haptic(.impact(.medium)) }
        }
        _ = rt.frame(at: 0)
        #expect(rt.takeHaptics().isEmpty)
        rt.update(at: 0) { _, tx in
            tx.haptic(.selection)
            tx.haptic(.notify(.success))
        }
        rt.pointerDown(at: Vec2(5, 5), at: 0.005)
        rt.pointerUp(at: Vec2(5, 5), at: 0.007)
        _ = rt.frame(at: 0.016)
        #expect(rt.state == 1)
        #expect(rt.takeHaptics() == [.selection, .success, .impact(.medium)])
        #expect(rt.takeHaptics().isEmpty)
    }

    @Test func distinctImpactStrengthsAndNotificationsReachPlatformMappings() {
        var queue = HapticQueue()
        let cues: [Haptic] = [.impact(.light), .impact(.soft), .impact(.heavy), .impact(.rigid),
                              .notify(HapticOutcome.success), .notify(.warning), .notify(.error)]
        queue.push(cues, at: 1)
        #expect(queue.take() == cues)
        #expect(cues.map(IOSHaptics.map) == [
            .impact(0), .impact(3), .impact(2), .impact(4), .notification(0), .notification(1), .notification(2)
        ])
        #expect(cues.map(AndroidHapticCue.init) == [
            .impactLight, .impactSoft, .impactHeavy, .impactRigid, .notifySuccess, .notifyWarning, .notifyError
        ])
        #expect(cues.compactMap { AppleHaptics.macOSPattern(for: $0) } ==
                [.alignment, .alignment, .generic, .generic])
    }

    @Test func liveAndHapticOnlyUpdatesRunWithoutCommittingOrKeepingTheRendererBusy() {
        let rt = Runtime(state: Live<Vec2>(.zero), viewport: Vec2(60, 60)) { offset, _ in
            el().size(20, 20).liveOffset(offset.binding).onPress { state, tx in
                tx.liveOnly()
                state.set(Vec2(12, 0))
                tx.haptic(.selection)
            }
        }
        _ = rt.frame(at: 0)
        let commits = rt.viewCommitCount
        rt.pointerDown(at: Vec2(5, 5), at: 0)
        rt.pointerUp(at: Vec2(5, 5), at: 0)
        _ = rt.frame(at: 0.050)
        #expect(rt.viewCommitCount == commits)
        #expect(rt.takeHaptics() == [.selection])
        let work = rt.updateIf(at: 0.050) { _, tx in
            tx.haptic(.impact(.rigid))
            return false
        }
        #expect(work)
        #expect(!rt.isStale)
        _ = rt.frame(at: 0.050)
        #expect(!rt.isAnimating)
        #expect(rt.viewCommitCount == commits)
        #expect(rt.takeHaptics() == [.impact(.rigid)])
    }

    @Test func onlyPresentedAndUnchangedVisibleFramesCanPlay() {
        let rt = Runtime(state: (), viewport: Vec2(60, 60)) { _, _ in
            el().onMount { _, tx in tx.haptic(.selection) }
        }
        _ = rt.frame(at: 0)
        var output: [Haptic] = []
        rt.flushWindowHaptics(play: true) { output.append($0) }
        #expect(output == [.selection])
        rt.update(at: 0.1) { _, tx in tx.haptic(.selection) }
        rt.flushWindowHaptics(play: false) { output.append($0) }
        rt.setLiveVisible(false)
        rt.update(at: 0.2) { _, tx in tx.haptic(.impact(.heavy)) }
        rt.flushWindowHaptics(play: true) { output.append($0) }
        rt.setLiveVisible(true)
        rt.update(at: 0.3) { _, tx in tx.haptic(.notify(.warning)) }
        OffscreenScope.suppressDialogs {
            rt.flushWindowHaptics(play: true) { output.append($0) }
        }
        #expect(output == [.selection])
        #expect(rt.takeHaptics().isEmpty)
    }

    @Test func disabledAndInertTargetsCannotQueueFeedback() {
        let rt = Runtime(state: 0, viewport: Vec2(80, 40)) { _, _ in
            row().size(80, 40)
                .child(el().key("disabled").size(20, 20).role(.button).label("Unavailable").disabled())
                .child(el().key("inert").size(20, 20).inert().onPress { count, tx in
                    count += 1
                    tx.haptic(.impact(.heavy))
                })
                .child(el().key("unused").size(20, 20).label("Unused").onPress { count, tx in
                    count += 1
                    tx.haptic(.selection)
                })
        }
        _ = rt.frame(at: 0)
        let commits = rt.commitCount
        for x: Float in [5, 25] {
            rt.pointerDown(at: Vec2(x, 5), at: 0.01)
            rt.pointerUp(at: Vec2(x, 5), at: 0.02)
        }
        _ = rt.frame(at: 0.05)
        #expect(!rt.isAnimating)
        #expect(rt.commitCount == commits)
        #expect(rt.state == 0)
        #expect(rt.takeHaptics().isEmpty)
    }

    @Test func anExplicitPointerHandlerRemainsCallableOnAFocusDisabledElement() {
        // El.disabled removes keyboard focus and accessible actions. Rust
        // leaves direct presses to the handler installed by the author.
        let rt = Runtime(state: 0, viewport: Vec2(80, 40)) { _, _ in
            el().key("guarded").label("Guarded").size(20, 20).onPress { count, tx in
                count += 1
                tx.haptic(.selection)
            }.disabled()
        }
        _ = rt.frame(at: 0)
        #expect(!rt.accessibilityAction("guarded", .press, at: 0.01))
        #expect(rt.takeHaptics().isEmpty)
        rt.pointerDown(at: Vec2(5, 5), at: 0.02)
        rt.pointerUp(at: Vec2(5, 5), at: 0.03)
        _ = rt.frame(at: 0.05)
        #expect(rt.focusedKey == nil)
        #expect(rt.state == 1)
        #expect(rt.takeHaptics() == [.selection])
    }
}

extension WindowHapticTests {
    @Test func boundedQueueCopiesWrappedTailBeforeItsHeadAndLeavesCooldownActive() {
        var queue = HapticQueue()
        let limit = HapticConstants.maxPending
        let cues = (0..<(limit + 5)).map { $0.isMultiple(of: 2) ? Haptic.selection : .success }
        for (i, cue) in cues.enumerated() { _ = queue.push(cue, at: Double(i)) }
        #expect(queue.count == limit)
        let drained = queue.take()
        #expect(drained == Array(cues.suffix(limit)))
        #expect(queue.count == 0)
        _ = queue.push(.selection, at: Double(cues.count - 1) + 0.005)
        #expect(queue.count == 0)
        _ = queue.push(.selection, at: Double(cues.count))
        let repeated = queue.take()
        #expect(repeated == [.selection])
    }
}
