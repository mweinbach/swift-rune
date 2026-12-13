import RuneHeadless
import Testing

@Suite struct HeadlessNavigationImportTests {
    @Test func navigationIsAvailableWithoutStyledBuilders() throws {
        var state = NavigationStackState("home")
        let event: NavigationEvent<String> = .push(id: "detail", now: 0)
        let effects: [NavigationEffect<String>] = Array(state.step(event))
        #expect(effects.first == .pushed("detail"))
        let retired1 = state.poll(0.36)
        #expect(retired1)
        let idle: NavigationPhase<String> = .idle
        #expect(state.phase == idle)
        #expect(state.lastDirection == NavigationDirection.push)
        let cfg = NavigationSwipeConfig().underlayParallax(0.25)
        let positions: NavigationOffsets = pageOffsets(progress: 0.5, width: 200, config: cfg)
        #expect(positions.underlayX == -25)
        #expect(decodeNavigationKey(.init(key: .browserBack)) == NavigationKeyAction.back)
    }
}
