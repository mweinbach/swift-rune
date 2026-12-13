import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Android animation and contrast accessibility settings")
struct AndroidAccessibilitySettingsTests {
    @Test func mergesAnimatorAndContrastSignalsAtPlatformThresholds() {
        for scale: Float? in [nil, 1, 0.25, -1, .nan, .infinity] {
            #expect(!AndroidMachine.androidAnimatorScaleIsReduced(scale, animatorsEnabled: nil))
            #expect(AndroidMachine.androidAnimatorScaleIsReduced(scale, animatorsEnabled: false))
        }
        #expect(AndroidMachine.androidAnimatorScaleIsReduced(0, animatorsEnabled: true))
        for level: Float? in [nil, 0, -1, 0.499, .infinity, .nan] {
            #expect(!AndroidMachine.androidContrastIsIncreased(false, uiModeContrast: level))
            #expect(AndroidMachine.androidContrastIsIncreased(true, uiModeContrast: level))
        }
        #expect(AndroidMachine.androidContrastIsIncreased(false, uiModeContrast: 0.5))
        #expect(AndroidMachine.androidContrastIsIncreased(false, uiModeContrast: 1))
    }

    @Test func changesDeduplicateReplayAndOnlyScheduleWhenAttached() {
        var state = AndroidMachineState()
        func step(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
            AndroidMachine.step(&state, event: event).array
        }
        #expect(step(.reducedMotionChanged(false)).isEmpty)
        #expect(step(.increasedContrastChanged(false)).isEmpty)
        #expect(step(.reducedMotionChanged(true)) == [.setReducedMotion(true)])
        #expect(step(.increasedContrastChanged(true)) == [.setIncreasedContrast(true)])
        #expect(step(.reducedMotionChanged(true)).isEmpty && step(.increasedContrastChanged(true)).isEmpty)
        #expect(step(.started) == [.setVisible(true)])
        #expect(step(.resumed) == [.setActive(true)])
        let attached = step(.surfaceCreated(widthPx: 1080, heightPx: 2400, scale: 3, dark: true))
        #expect(attached.contains(.setIncreasedContrast(true)))
        #expect(attached.contains(.setReducedMotion(true)))
        #expect(step(.frame) == [.drawFrame])
        #expect(step(.frameDone(animating: false)).isEmpty)
        #expect(step(.reducedMotionChanged(false)) == [.setReducedMotion(false), .scheduleFrame])
        #expect(step(.reducedMotionChanged(false)).isEmpty)
        #expect(step(.frame) == [.drawFrame])
        #expect(step(.frameDone(animating: false)).isEmpty)
        #expect(step(.increasedContrastChanged(false)) == [.setIncreasedContrast(false), .scheduleFrame])
        #expect(step(.increasedContrastChanged(false)).isEmpty)
        _ = step(.destroy)
        #expect(step(.reducedMotionChanged(true)).isEmpty && step(.increasedContrastChanged(true)).isEmpty)
    }

    @Test func memoAndNewPagesSeeTheLiveValuesAndResetWhenPopped() throws {
        var motion = false, effective = false, contrast = false, builds = 0
        let app = App(title: "prefs", size: Vec2(320, 480), state: 0) { _, cx in
            motion = cx.systemReducedMotion()
            effective = cx.isReducedMotion()
            contrast = cx.systemIncreasedContrast()
            return memo("prefs", deps: 0) {
                builds += 1
                return el().size(30, 30)
            }
        }
        let host = AndroidHostCoordinator()
        host.pages.setInitial([AppWindowSpec.fromApp("main", app).boxed()])
        host.handle(.started)
        host.handle(.resumed)
        host.handle(.surfaceCreated(widthPx: 640, heightPx: 960, scale: 2, dark: false))
        host.handle(.frame)
        #expect(!motion && !effective && !contrast)
        let before = builds
        host.handle(.reducedMotionChanged(true))
        host.handle(.increasedContrastChanged(true))
        host.handle(.frame)
        #expect(motion && effective && contrast)
        #expect(builds > before)
        _ = host.pages.openPage(.fromApp("detail", app))
        let detail = try #require((host.pages.topPage as? AndroidTypedPage<Int>)?.underlyingRuntime)
        #expect(detail.systemReducedMotion() && detail.systemIncreasedContrast())
        host.handle(.reducedMotionChanged(false))
        host.handle(.increasedContrastChanged(false))
        #expect(host.pages.handleBack() == .consumed)
        host.handle(.frame)
        #expect(!motion && !effective && !contrast)
    }

    @Test func nativePacketChangesReachTheViewBeforeATreeIsActive() {
        let runtime = Runtime(state: 0, viewport: Vec2(400, 500), pixelScale: 1) { _, _ in el() }
        let host = AndroidHostSettings()
        let packet = Data(#"{"fontScale":1,"touch":true,"animatorScale":0,"uiContrast":0.5}"#.utf8)
        #expect(host.apply("systemSettings", data: packet, to: runtime) == true)
        #expect(host.apply("systemSettings", data: packet, to: runtime) == false)
        #expect(runtime.systemReducedMotion() && runtime.systemIncreasedContrast())
        let normal = Data(#"{"fontScale":1,"touch":true,"animatorScale":1,"uiContrast":-1}"#.utf8)
        #expect(host.apply("systemSettings", data: normal, to: runtime) == true)
        #expect(!runtime.systemReducedMotion())
        #expect(runtime.systemIncreasedContrast() == SystemPreferences.increasedContrastPreset())
        let forced = AndroidHostSettings(forceReducedMotion: true)
        #expect(forced.apply("systemSettings", data: normal, to: runtime) == true)
        #expect(runtime.systemReducedMotion())
    }
}
