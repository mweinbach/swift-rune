import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Android host settings and window visibility")
struct AndroidHostSettingsTests {
    @Test func clampsFontScaleAndRejectsNonpositiveValues() {
        #expect(AndroidMachine.defaultTextScale == 1)
        for value: Float in [1, 0.85, 1.3, 2] { #expect(AndroidMachine.sanitizeTextScale(value) == value) }
        #expect(AndroidMachine.sanitizeTextScale(0.05) == 0.25)
        #expect(AndroidMachine.sanitizeTextScale(20) == 5)
        for value: Float in [0, -0.0, -4, .nan, .infinity, -.infinity] {
            #expect(AndroidMachine.sanitizeTextScale(value) == 1)
        }
    }

    @Test func startupReplayDeduplicationSchedulingAndTeardown() {
        var state = AndroidMachineState()
        func step(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
            AndroidMachine.step(&state, event: event).array
        }
        #expect(step(.textScaleChanged(.nan)).isEmpty)
        #expect(step(.textScaleChanged(2)) == [.setTextScale(2)])
        #expect(step(.textScaleChanged(2)).isEmpty)
        #expect(state.pendingWake)
        let crease = DisplayFeature.fold([100, 0, 0, 500], orientation: .vertical, state: .halfOpened)
        #expect(step(.displayFeaturesChanged([crease])) == [.setDisplayFeatures([crease])])
        #expect(step(.displayFeaturesChanged([crease])).isEmpty)
        #expect(step(.touchControlsChanged(false)) == [.setTouchControls(false)])
        #expect(step(.reducedTransparencyChanged(true)) == [.setReducedTransparency(true)])
        #expect(step(.accentChanged(.default)) == [.setAccent(.default)])
        #expect(step(.started) == [.setVisible(true)])
        #expect(step(.started).isEmpty)
        #expect(step(.resumed) == [.setActive(true)])
        let created = step(.surfaceCreated(widthPx: 600, heightPx: 1200, scale: 2, dark: false))
        #expect(created == [
            .attachSurface(viewport: Vec2(300, 600), scale: 2), .setDark(false),
            .setSafeArea(.zero), .setKeyboardInset(0), .setDisplayFeatures([crease]),
            .setTouchControls(false), .setAccent(.default), .setReducedTransparency(true),
            .setTextScale(2), .scheduleFrame
        ])
        #expect(step(.frame) == [.drawFrame])
        #expect(step(.textScaleChanged(8)) == [.setTextScale(5), .scheduleFrame])
        #expect(step(.textScaleChanged(10)).isEmpty)
        #expect(step(.displayFeaturesChanged([])) == [.setDisplayFeatures([])])
        #expect(step(.paused) == [.cancelFrame, .setActive(false)])
        #expect(step(.stopped) == [.setVisible(false)])
        #expect(step(.resumed) == [.setVisible(true), .setActive(true), .scheduleFrame])
        #expect(step(.stopped) == [.cancelFrame, .setActive(false), .setVisible(false)])
        #expect(step(.destroy).last == .shutdown)
        #expect(step(.textScaleChanged(1)).isEmpty)
        #expect(state.textScale == 5 && !state.resumed && !state.started)
    }

    @Test func foldTuplesRejectInvalidTypesAndKeepZeroWidthCreases() {
        let raw: [Int32] = [
            800, 0, 800, 1600, 1, 2,
            0, 720, 1440, 768, 2, 1,
            8, 7, 6, 5, 1, 1, 4, 4, 4, 4, 1, 1,
            4, 4, 6, 6, 99, 1, 4, 4, 6, 6, 1, 0, 1, 2
        ]
        #expect(AndroidMachine.decodeDisplayFeatures(raw, scale: 2) == [
            .fold([400, 0, 0, 800], orientation: .vertical, state: .halfOpened),
            .hinge([0, 360, 720, 24], orientation: .horizontal, state: .flat)
        ])
        #expect(AndroidMachine.decodeDisplayFeatures([1, 2], scale: .nan).isEmpty)
        #expect(AndroidMachine.decodeDisplayFeatures([-10, -20, 600, 0, 1, 2], scale: .infinity).first?.isTabletop == true)
    }

    @Test func pageStackForwardsLivePreferencesToMemosAndNewPages() throws {
        var builds = 0
        let entry = App(title: "test", size: Vec2(360, 600), state: 1) { _, cx in
            let scale = cx.systemTextScale()
            let width = cx.displayFeatures().first?.bounds.x ?? 10
            let child: El<Int> = memo("probe", deps: 0) {
                builds += 1
                return el().size(width, 40 * scale).frameMotion(.instant)
            }
            return col().sizeFull().child(child)
        }
        let host = AndroidHostCoordinator()
        host.pages.setInitial([AppWindowSpec.fromApp("main", entry).boxed()])
        let root = try #require((host.pages.topPage as? AndroidTypedPage<Int>)?.underlyingRuntime)
        #expect(!root.windowFocused && !root.liveVisible)
        host.handle(.started)
        #expect(!root.windowFocused && root.liveVisible)
        host.handle(.textScaleChanged(2))
        host.handle(.displayFeaturesChanged([.fold([80, 0, 0, 640], orientation: .vertical, state: .flat)]))
        host.handle(.surfaceCreated(widthPx: 720, heightPx: 1200, scale: 2, dark: false))
        host.handle(.resumed)
        host.handle(.frame)
        #expect(root.windowFocused && root.touchControls())
        #expect(root.find("probe") == Vec2(40, 40))
        let first = builds
        host.handle(.textScaleChanged(1.5))
        host.handle(.frame)
        #expect(root.find("probe") == Vec2(40, 30))
        #expect(builds > first)
        host.handle(.touchControlsChanged(false))
        host.handle(.reducedTransparencyChanged(true))
        _ = host.pages.openPage(.fromApp("other", entry))
        let other = try #require((host.pages.topPage as? AndroidTypedPage<Int>)?.underlyingRuntime)
        #expect(other !== root && !root.liveVisible && !root.windowFocused)
        #expect(other.systemTextScale() == 1.5 && !other.touchControls())
        #expect(other.displayFeatures() == root.displayFeatures())
        #expect(other.systemReducedTransparency())
        host.handle(.textScaleChanged(0.8))
        #expect(host.pages.handleBack() == .consumed)
        #expect(root.systemTextScale() == 0.8 && root.liveVisible && root.windowFocused)
        host.handle(.paused)
        #expect(!root.windowFocused && root.liveVisible)
        host.handle(.stopped)
        #expect(!root.liveVisible)
    }

    @Test func receivesJavaSettingsIndependentlyOfAccessibilityAndSecondaryPointer() {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(400, 600), pixelScale: 1) { _, _ in el() }
        let host = AndroidHostSettings()
        let settings = Data(#"{"touch":true,"fontScale":1.4,"accent":-65536,"selection":1073742079,"blurEnabled":false}"#.utf8)
        #expect(host.apply("systemSettings", data: settings, to: runtime) == true)
        #expect(runtime.systemTextScale() == 1.4)
        #expect(runtime.systemReducedTransparency() && runtime.touchControls())
        #expect(runtime.systemAccent().accent(dark: false) == Color.srgb(1, 0, 0, 1))
        #expect(runtime.systemAccent().selection(dark: true) == Color.srgb(0, 0, 1, Float(64) / 255))
        runtime.setPrimaryPointer(.hover)
        #expect(host.apply("systemSettings", data: settings, to: runtime) == false)
        #expect(!runtime.touchControls())
        let features = Data(#"{"values":[0,500,800,500,1,2],"density":2}"#.utf8)
        #expect(host.apply("displayFeatures", data: features, to: runtime) == true)
        #expect(runtime.displayFeatures().first == .fold([0, 250, 400, 0], orientation: .horizontal, state: .halfOpened))
        #expect(host.apply("displayFeatures", data: features, to: runtime) == false)
        #expect(host.apply("displayFeatures", data: Data(), to: runtime) == false)
        #expect(host.apply("other", data: Data(), to: runtime) == nil)
    }
}
