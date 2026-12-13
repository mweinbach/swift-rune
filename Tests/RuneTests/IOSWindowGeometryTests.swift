import Testing
@testable import Rune

@Suite("iOS scene scale and keyboard geometry")
struct IOSWindowGeometryTests {
    private typealias Scale = IOSDisplayScaleInputs
    private typealias Keyboard = IOSKeyboardGeometry

    @Test func attachedSceneOverridesLayerDefaultsAndDetachedContentSurvivesUnspecifiedTraits() {
        var scale = Scale(windowSceneScreen: 3, windowScreen: 2, traitDisplay: 1.5, currentContent: 1)
        #expect(scale.resolved() == 3)
        scale.windowSceneScreen = nil
        #expect(scale.resolved() == 2)
        scale.windowScreen = nil
        #expect(scale.resolved() == 1.5)
        scale.traitDisplay = 0
        scale.currentContent = 2.5
        #expect(scale.resolved() == 2.5)
        for bad in [Float.nan, .infinity, -.infinity, 0, -1] {
            scale.windowSceneScreen = bad
            scale.windowScreen = bad
            scale.traitDisplay = bad
            #expect(scale.resolved() == 2.5)
            scale.currentContent = bad
            #expect(scale.resolved() == 1)
            scale.currentContent = 2.5
        }
        #expect(Scale(windowSceneScreen: 200).resolved() == 8)
        #expect(Scale(windowScreen: 0.04, traitDisplay: 2).resolved() == 0.5)
    }

    @Test func equalSizeMoveBetweenDisplaysResizesSurfaceEvenAfterUIKitUpdatesBothScales() {
        var state = IOSHostState()
        let vp = SIMD2<Float>(375.5, 700)
        let retina = Scale(windowSceneScreen: 3, currentContent: 1).resolved()
        let first = IOSHostMachine.step(&state, .windowAttached(viewport: vp, scale: retina, dark: false, safeArea: .zero))
        #expect(first.contains(.attachSurface(viewport: vp, scale: 3)))
        #expect(IOSInsets.drawableSizePx(vp, scale: retina).width == 1127)
        for target: Float in [2, 1, 3] {
            let scale = Scale(windowSceneScreen: target, windowScreen: retina, traitDisplay: target, currentContent: retina)
            #expect(scale.resolved() == target)
            #expect(Scale.shouldNotifyScaleChange(viewOrLayerUpdated: false, previousTraitScale: nil,
                                                  attachedSurfaceScale: state.surface.attachedScale, resolved: target))
            let moved = IOSHostMachine.step(&state, .layoutChanged(viewport: vp, scale: target))
            #expect(moved.contains(.resizeSurface(viewport: vp, scale: target)))
            #expect(state.surface.attachedScale == target)
            #expect(!Scale.shouldNotifyScaleChange(viewOrLayerUpdated: false, previousTraitScale: target,
                                                   attachedSurfaceScale: state.surface.attachedScale, resolved: target))
        }
    }

    @Test func notifyOnlyForChangedTraitViewLayerOrSurfaceAndIgnoreInvalidPreviousTrait() {
        #expect(!Scale.scaleDiffers(current: 3.00004, target: 3))
        #expect(Scale.scaleDiffers(current: 3.0002, target: 3))
        #expect(Scale.scaleDiffers(current: 0, target: 0))
        #expect(Scale.scaleDiffers(current: .nan, target: 1))
        #expect(Scale.shouldNotifyScaleChange(viewOrLayerUpdated: true, previousTraitScale: 2,
                                              attachedSurfaceScale: nil, resolved: 2))
        #expect(Scale.shouldNotifyScaleChange(viewOrLayerUpdated: false, previousTraitScale: 1,
                                              attachedSurfaceScale: 2, resolved: 2))
        for previous in [Float.nan, 0, -1, .infinity, 2] {
            #expect(!Scale.shouldNotifyScaleChange(viewOrLayerUpdated: false, previousTraitScale: previous,
                                                   attachedSurfaceScale: 2, resolved: 2))
        }
        #expect(!Scale.shouldNotifyScaleChange(viewOrLayerUpdated: false, previousTraitScale: 20,
                                               attachedSurfaceScale: 8, resolved: 8))
    }

    @Test func keyboardFramesAreViewRelativeAndExcludeTheParkedGuide() {
        let view = SIMD4<Float>(0, 0, 393, 852)
        #expect(Keyboard.keyboardInset(view: view, keyboard: [0, 540, 393, 312]) == 312)
        #expect(Keyboard.keyboardInset(view: [0, 0, 393, 400], keyboard: [0, 260, 393, 312]) == 140)
        #expect(Keyboard.keyboardInset(view: [0, 0, 393, 200], keyboard: [0, -50, 393, 312]) == 200)
        #expect(Keyboard.keyboardInset(view: [0, 0, 300, 800], keyboard: [320, 500, 300, 300]) == 0)
        #expect(Keyboard.keyboardInset(view: [20, 10, 320, 400], keyboard: [100, 250, 120, 80]) == 160)
        #expect(Keyboard.guideInset(view: view, guide: [0, 818, 393, 34], bottomSafeArea: 34) == 0)
        #expect(Keyboard.guideInset(view: view, guide: [0, 540, 393, 312], bottomSafeArea: 34) == 312)
        for y: Float in [852, 900, -312, .nan, .infinity] {
            #expect(Keyboard.keyboardInset(view: view, keyboard: [0, y, 393, 312]) == 0)
        }
        for height: Float in [0, -1, .nan, .infinity] {
            #expect(Keyboard.keyboardInset(view: view, keyboard: [0, 540, 393, height]) == 0)
            #expect(Keyboard.keyboardInset(view: [0, 0, height, 852], keyboard: [0, 540, 393, 312]) == 0)
        }
    }

    @Test func keyboardInsetPersistsAcrossAttachmentAndCoalescesUnchangedFrames() {
        var state = IOSHostState()
        #expect(IOSHostMachine.step(&state, .keyboardInsetChanged(312)).isEmpty)
        let attached = IOSHostMachine.step(&state, .windowAttached(
            viewport: [393, 852], scale: 3, dark: false, safeArea: [47, 0, 34, 0]))
        #expect(attached.contains(.setKeyboardInset(312)))
        #expect(IOSHostMachine.step(&state, .keyboardInsetChanged(312)).isEmpty)
        #expect(IOSHostMachine.step(&state, .keyboardInsetChanged(0)).contains(.setKeyboardInset(0)))
        #expect(state.safeArea == SIMD4(47, 0, 34, 0))
    }

    @Test func objcKeyboardFramesRejectArbitraryValuesOfTheSameSize() {
        for type in ["{CGRect={CGPoint=dd}{CGSize=dd}}", "{CGRect={CGPoint=ff}{CGSize=ff}}",
                     "{?={?=dd}{?=dd}}", "{?={?=ff}{?=ff}}"] {
            #expect(Keyboard.objcTypeIsCGRect(type))
        }
        for type in ["", "d", "{CGRect=dddd}", "{CGRect={CGPoint=dd}{CGSize=ff}}", "{UIEdgeInsets=dddd}"] {
            #expect(!Keyboard.objcTypeIsCGRect(type))
        }
    }
}
