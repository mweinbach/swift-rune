// crates/rune/src/platform/ios/chrome_tests.rs
import Testing
@testable import Rune

@Suite struct IOSSystemChromeTests {
    @Test func masksMatchUIKitIncludingLandscapeOrdering() {
        #expect(IOSSystemChrome.orientationMask(nil) == nil)
        #expect(IOSSystemChrome.orientationMask([]) == nil)
        #expect(IOSSystemChrome.orientationMask(.portrait) == 2)
        #expect(IOSSystemChrome.orientationMask(.portraitUpsideDown) == 4)
        #expect(IOSSystemChrome.orientationMask(.landscapeLeft) == 16)
        #expect(IOSSystemChrome.orientationMask(.landscapeRight) == 8)
        #expect(IOSSystemChrome.orientationMask(.landscape) == 24)
        #expect(IOSSystemChrome.orientationMask(.allButUpsideDown) == 26)
        #expect(IOSSystemChrome.orientationMask(.all) == 30)
    }

    @Test func edgeAndStyleConstantsRoundTripThroughTheEmbeddedSnapshot() {
        let initial = IOSSystemChrome(SystemChrome())
        #expect(!initial.hasOrientations && initial.orientationMask == 0)
        #expect(!initial.statusBarHidden && initial.statusBarStyle == 0)
        #expect(!initial.homeIndicatorAutoHidden && initial.deferredSystemGestureEdges == 0)
        let custom = IOSSystemChrome(SystemChrome(orientations: [.portrait, .landscapeLeft],
            statusBarHidden: true, statusBarStyle: .dark, homeIndicatorAutoHidden: true,
            deferredSystemGestureEdges: [.top, .right]))
        #expect(custom.hasOrientations && custom.orientationMask == 18)
        #expect(custom.statusBarHidden && custom.statusBarStyle == 3)
        #expect(custom.homeIndicatorAutoHidden && custom.deferredSystemGestureEdges == 9)
        let light = IOSSystemChrome(SystemChrome().statusBarStyle(.light).deferredSystemGestureEdges(.all))
        #expect(light.statusBarStyle == 1 && light.deferredSystemGestureEdges == 15)
        for mask: UInt8 in 0...15 {
            let chrome = SystemChrome().deferredSystemGestureEdges(.init(rawValue: mask))
            #expect(IOSSystemChrome(chrome).deferredSystemGestureEdges == UInt32(mask))
        }
    }

    @Test func selectivelyRefreshOnlyChangedCategories() {
        let initial = SystemChrome()
        let unchanged = IOSChromeUpdatePlan(from: initial, to: initial, supportsIOS16: true)
        #expect(!initial.diff(initial).any)
        #expect(!unchanged.statusBar && !unchanged.homeIndicator && !unchanged.deferredEdges)
        #expect(unchanged.orientations == .none)
        let full = initial.orientations(.landscape).statusBarHidden(true)
        let recent = IOSChromeUpdatePlan(from: initial, to: full, supportsIOS16: true)
        #expect(recent.statusBar && recent.orientations == .ios16)
        #expect(!recent.homeIndicator && !recent.deferredEdges)
        let old = IOSChromeUpdatePlan(from: full, to: initial, supportsIOS16: false)
        #expect(old.orientations == .legacy)
        let edges = full.deferredSystemGestureEdges(.top).homeIndicatorAutoHidden(true)
        let onlyEdges = IOSChromeUpdatePlan(from: full, to: edges, supportsIOS16: true)
        #expect(!onlyEdges.statusBar && onlyEdges.orientations == .none)
        #expect(onlyEdges.homeIndicator && onlyEdges.deferredEdges)
        let style = IOSChromeUpdatePlan(from: full, to: full.statusBarStyle(.dark), supportsIOS16: false)
        #expect(style.statusBar && style.orientations == .none)
    }
}
