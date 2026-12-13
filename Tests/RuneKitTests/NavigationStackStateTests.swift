import Rune
import RuneKit
import Testing

@Suite("Navigation stack transitions and leading-edge gestures")
struct NavigationStackStateTests {
    @Test func focusGenerationChangesOnlyWhenNavigationCommits() {
        var stack = NavigationStackState("home")
        #expect(stack.focusGeneration == 0)
        let popped = stack.pop()
        let toRoot = stack.popToRoot()
        let settled = stack.settle()
        #expect(popped == nil && toRoot.isEmpty && !settled)
        #expect(stack.focusGeneration == 0)
        let push = Array(stack.pushAt("list", now: 1))
        #expect(push.contains(.focusTop) && stack.focusGeneration == 1)
        let expired = stack.poll(10)
        stack.setReducedMotion(false)
        #expect(expired && stack.focusGeneration == 1)
        stack.beginSwipe(width: 400, now: 11)
        stack.updateSwipe(offset: 40, width: 400, now: 11.2)
        let cancelled = Array(stack.endSwipe(velocity: 0, now: 11.25))
        #expect(!cancelled.contains(.focusTop) && stack.focusGeneration == 1)
        let cancelFinished = stack.settle()
        #expect(cancelFinished && stack.focusGeneration == 1)
        let replaced = Array(stack.replaceWithEffects("settings"))
        #expect(replaced.contains(.focusTop) && stack.focusGeneration == 2)
        stack.beginSwipe(width: 400, now: 12)
        stack.updateSwipe(offset: 220, width: 400, now: 12.3)
        let committed = Array(stack.endSwipe(velocity: 0, now: 12.4))
        #expect(committed.contains(.focusTop) && stack.focusGeneration == 3)
    }

    @Test func logicalStackLeadsTheAnimationAndOldDeadlinesAreIgnored() throws {
        #expect(NavigationStackState<Int>.withEntries([]) == nil)
        var stack = try #require(NavigationStackState.withEntries([1, 2, 3, 2]))
        #expect(stack.previous == 3)
        let effects = Array(stack.pushAt(5, now: 10))
        let (first, due) = try #require(stack.due)
        #expect(due == 10.35)
        #expect(effects == [.pushed(5), .wakeAt(attempt: first, due: due), .focusTop])
        #expect(stack.top == 5 && stack.underlay == 2)
        let removed = stack.popTo(2)
        #expect(removed == [5])
        #expect(stack.entries == [1, 2, 3, 2])
        #expect(stack.underlay == 2 && stack.lastDirection == .pop)
        #expect(stack.popTo(2).isEmpty)
        #expect(stack.popTo(9).isEmpty)
        let current = try #require(stack.due)
        let finished1 = stack.finishTransition(first)
        #expect(!finished1)
        let retired2 = stack.poll(current.due - 0.0001)
        #expect(!retired2)
        let retired3 = stack.poll(current.due)
        #expect(retired3)
        let retired4 = stack.poll(40)
        #expect(!retired4)
        let settled5 = stack.settle()
        #expect(!settled5)
        #expect(stack.replace(4) == 2)
        #expect(stack.lastDirection == .replace)
        #expect(stack.popToRoot() == [2, 3, 4])
        #expect(stack.entries == [1])
        #expect(stack.pop() == nil)
        #expect(stack.popToRoot().isEmpty)
        let settled6 = stack.settle()
        #expect(settled6)
    }

    @Test func allEventsDeliverEffectsInOrder() throws {
        var s = NavigationStackState(root: "home").withTransitionDuration(1.5)
        s.step(.push(id: "second", now: 1))
        s.step(.push(id: "third", now: 3))
        let popped = Array(s.step(.popTo(target: "home", now: 4)))
        let attempt = try #require(s.due).attempt
        #expect(popped == [.popped("third"), .wakeAt(attempt: attempt, due: 5.5), .focusTop])
        #expect(s.entries == ["home"])
        #expect(s.phase == .popping(removed: "third", startProgress: 0, velocity: 0, attempt: attempt, due: 5.5))
        #expect(s.step(.transitionFinished(attempt: attempt)).isEmpty)
        #expect(!s.isTransitioning)
        #expect(Array(s.step(.replace(id: "root"))) == [.replaced(from: "home", to: "root"), .focusTop])
        s.push("x")
        s.push("y")
        #expect(Array(s.step(.pop(now: 1))).first == .popped("y"))
        #expect(Array(s.step(.popToRoot(now: 2))).first == .popped("x"))
        #expect(s.root == "root")
    }

    @Test func rootAndOutOfOrderSwipeEventsAreHarmless() {
        var s = NavigationStackState(0)
        #expect(s.step(.swipeStart(width: 320, now: 0)).isEmpty)
        #expect(s.step(.swipeMove(offset: 99, width: 320, now: 0.2)).isEmpty)
        #expect(s.step(.swipeEnd(velocity: 999, cancelled: false, now: 0.3)).isEmpty)
        #expect(!s.canPop && s.previous == nil)
        #expect(!s.isSwiping && s.underlay == nil)
    }

    @Test func shortSwipeSettlesBackWithMinimumDuration() throws {
        var s = NavigationStackState(0).withTransitionDuration(1)
        s.push(1)
        let old = try #require(s.due)
        #expect(Array(s.beginSwipe(width: 400, now: 1)) == [.swipeLiveChanged(offset: 0, progress: 0)])
        let finished7 = s.finishTransition(old.attempt)
        #expect(!finished7)
        let live = s.updateSwipe(offset: 40, width: 400, now: 2)
        #expect(Array(live) == [.swipeLiveChanged(offset: 40, progress: 0.1)])
        #expect(s.swipeOffset == 40 && s.swipeProgress == 0.1)
        #expect(s.swipeVelocity == 40 && s.underlay == 0)
        let result = Array(s.endSwipe(now: 2.01))
        let (token, due) = try #require(s.due)
        #expect(abs(due - 2.16) < 1e-7)
        #expect(result == [.swipeCancelled(fromProgress: 0.1, velocity: 40), .wakeAt(attempt: token, due: due)])
        #expect(s.top == 1 && s.underlay == 0)
        let finished8 = s.finishTransition(token)
        #expect(finished8)
        #expect(s.swipeProgress == 0 && s.swipeVelocity == 0 && s.swipeOffset == 0)
    }

    @Test func longSlowSwipeAndShortFlickCommit() throws {
        for (offset, duration) in [(Float(160), 1.0), (40, 0.0625), (400, 1.0)] {
            var s = NavigationStackState(0).withTransitionDuration(1)
            s.push(1)
            s.step(.swipeStart(width: 400, now: 0))
            s.step(.swipeMove(offset: offset, width: 400, now: duration))
            let effects = Array(s.step(.swipeEnd(velocity: nil, cancelled: false, now: duration)))
            let (attempt, due) = try #require(s.due)
            let p = offset / 400
            #expect(abs(due - duration - max(0.15, Double(1 - p))) < 1e-6)
            #expect(effects == [
                .swipeCommitted(progress: p, velocity: offset / Float(duration)),
                .popped(1), .wakeAt(attempt: attempt, due: due), .focusTop
            ])
            #expect(s.underlay == 0 && s.top == 0)
            let retired9 = s.poll(due)
            #expect(retired9)
        }
    }

    @Test func pauseBeforeLiftAndDirectionReversalSuppressFlicks() {
        for updateAtRest in [true, false] {
            var s = NavigationStackState(0)
            s.push(1)
            s.beginSwipe(width: 400, now: 0)
            s.updateSwipe(offset: 60, width: 400, now: 0.05)
            #expect(s.swipeVelocity > 300)
            if updateAtRest {
                s.updateSwipe(offset: 60, width: 400, now: 0.3)
                #expect(s.swipeVelocity == 0)
            }
            #expect(Array(s.endSwipe(now: 0.31)).first == .swipeCancelled(fromProgress: 0.15, velocity: 0))
            s.beginSwipe(width: 400, now: 1)
            s.updateSwipe(offset: 400, width: 400, now: 1.5)
            s.updateSwipe(offset: 200, width: 400, now: 1.6)
            #expect(s.swipeVelocity < -300)
            s.endSwipe(now: 1.6)
            #expect(s.top == 1)
            s.beginSwipe(width: 400, now: 2)
            s.updateSwipe(offset: 300, width: 400, now: 2.5)
            s.endSwipe(velocity: 900, cancelled: true, now: 2.5)
            #expect(s.top == 1)
        }
    }

    @Test func reducedMotionPreservesUserTrackingAndEliminatesTimedPhases() {
        var s = NavigationStackState(0)
        s.push(1)
        s.step(.setReducedMotion(true))
        #expect(s.phase.isIdle)
        #expect(Array(s.push(2)) == [.pushed(2), .focusTop])
        s.setReducedMotion(false)
        s.beginSwipe(width: 200, now: 0)
        s.setReducedMotion(true)
        #expect(s.isSwiping)
        s.updateSwipe(offset: 100, width: 200, now: 1)
        #expect(Array(s.endSwipe(velocity: 0, now: 1)) == [.swipeCommitted(progress: 0.5, velocity: 0), .popped(2), .focusTop])
        #expect(s.due == nil && s.phase.isIdle)
        #expect(s.pop() == 1 && s.root == 0)
    }

    @Test func malformedSamplesAndThresholdsStayFinite() {
        let cfg = NavigationSwipeConfig(
            edgeWidth: .nan, commitProgress: .nan, commitVelocity: -.infinity,
            minFlickProgress: .nan, underlayParallax: .infinity, maxScrimOpacity: .nan
        )
        #expect(cfg.sanitized() == .init())
        #expect(cfg.edgeWidth(.nan).edgeWidth == 0)
        #expect(!cfg.shouldCommit(progress: 0.049, velocity: 1_000))
        #expect(!cfg.shouldCommit(progress: 0.8, velocity: -300))
        #expect(cfg.shouldCommit(progress: 0.35, velocity: 0))
        #expect(!cfg.commitVelocity(0).shouldCommit(progress: 0.1, velocity: 1_000))
        var s = NavigationStackState(0).withSwipeConfig(cfg).withTransitionDuration(.nan)
        s.push(1)
        s.beginSwipe(width: .nan, now: .nan)
        s.updateSwipe(offset: -100, width: .nan, now: .nan)
        #expect(s.swipeProgress == 0)
        s.updateSwipe(offset: 800, width: 400, now: 0)
        s.updateSwipe(offset: .nan, width: 0, now: 0.5)
        #expect(s.swipeProgress == 1 && s.swipeOffset == 400)
        #expect(Array(s.endSwipe(velocity: .nan, now: .nan)).first == .swipeCommitted(progress: 1, velocity: 0))
    }

    @Test func offsetsAndBrowserKeyRespectDirectionAndModifiers() {
        let a = pageOffsets(progress: 0.5, width: 200)
        let b = pageOffsets(progress: 0.5, width: 200, rtl: true)
        #expect(a.topX == 100 && abs(a.underlayX + 30) < 1e-5)
        #expect(b.topX == -100 && b.underlayX == -a.underlayX)
        #expect(a.scrimOpacity == 0.07 && b.scrimOpacity == 0.07)
        #expect(pageOffsets(progress: 2, width: .infinity) == .init(topX: 0, underlayX: 0, scrimOpacity: 0))
        #expect(decodeNavigationKey(.init(key: .browserBack)) == .back)
        #expect(decodeNavigationKey(.init(key: .browserForward)) == nil)
        #expect(decodeNavigationKey(.init(key: .escape)) == nil)
        for modifier in [Mods(shift: true), Mods(cmd: true), Mods(ctrl: true), Mods(alt: true), Mods(logo: true)] {
            #expect(decodeNavigationKey(.init(key: .browserBack, mods: modifier)) == nil)
        }
    }
}
