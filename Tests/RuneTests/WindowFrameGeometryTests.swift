import Testing
import RuneMotion
@testable import Rune

struct WindowFrameGeometryTests {
    @Test func acceptsNegativeCoordinatesButRejectsUnusableFramesAndSprings() {
        let valid: [Float] = [-1920.5, -420.25, 800, 600]
        #expect(WindowFrame.sanitizeFrame(valid) == valid)
        let invalid: [[Float]] = [
            [], [1, 2, 3], [1, 2, 3, 4, 5], [.nan, 0, 400, 300], [0, .infinity, 400, 300],
            [0, 0, 0, 300], [0, 0, 400, -10], [0, 0, .nan, 300], [0, 0, 400, -.infinity]
        ]
        for frame in invalid { #expect(WindowFrame.sanitizeFrame(frame) == nil) }
        #expect(WindowFrame.sanitizeSpring(.none) == nil)
        let spring = Spring(duration: 0.25, bounce: 0.15)
        #expect(WindowFrame.sanitizeSpring(spring) == spring)
        for invalid: Float in [0, -.infinity, .infinity, 1e4, .nan] {
            var candidate = spring
            candidate.duration = invalid
            #expect(WindowFrame.sanitizeSpring(candidate) == nil)
        }
        for invalid: Float in [-1, 1, .nan] {
            var candidate = spring
            candidate.bounce = invalid
            #expect(WindowFrame.sanitizeSpring(candidate) == nil)
        }
        let request = WindowFrameRequest(size: (400, 300), animate: true, spring: spring)
        #expect(request.resolveTxSpring(snaps: false, reducedMotion: false, motion: nil) == MotionTokens.DEFAULT)
        #expect(request.resolveTxSpring(snaps: false, reducedMotion: false, motion: spring) == spring)
        #expect(request.resolveTxSpring(snaps: true, reducedMotion: false, motion: spring) == nil)
        #expect(request.resolveTxSpring(snaps: false, reducedMotion: true, motion: spring) == nil)
        #expect(request.resolveHandleSpring(reducedMotion: false) == spring)
        #expect(request.resolveHandleSpring(reducedMotion: true) == nil)
    }

    @Test func laterOriginAndCenterSupersedeEachOtherButKeepIndependentRequests() {
        let automatic = WindowFrameRequest(size: (400, 300), animate: true, spring: .default, automatic: true)
        let center = WindowFrameRequest(center: true)
        let position = WindowFrameRequest(origin: (-10, 20), animate: true, spring: .snappy)
        let drag = WindowFrameRequest(resizeDrag: .southEast)
        #expect(!drag.hasFrameChange && !drag.notifies)
        #expect(!automatic.merged(with: drag).notifies)
        #expect(!drag.merged(with: automatic).notifies)
        #expect(!automatic.merged(with: automatic).notifies)
        let moved = automatic.merged(with: center).merged(with: position).merged(with: drag)
        #expect(moved.origin?.0 == -10 && moved.origin?.1 == 20)
        #expect(moved.size?.0 == 400 && moved.size?.1 == 300)
        #expect(moved.resizeDrag == .southEast && !moved.center && moved.notifies)
        #expect(moved.spring == Spring.snappy)
        let centered = moved.merged(with: center)
        #expect(centered.center && centered.origin == nil && centered.spring == Spring.snappy)
        let sized = centered.merged(with: automatic)
        #expect(sized.center && sized.notifies && sized.spring == Spring.default)
    }

    @Test func explicitTargetsClampToVisibleAreaAcrossAllAnchorsAndScreenChoices() {
        let primary: ([Float], [Float]) = ([0, 0, 1920, 1080], [0, 32, 1920, 1000])
        let right: ([Float], [Float]) = ([1920, 0, 2560, 1440], [1920, 32, 2560, 1360])
        let left: ([Float], [Float]) = ([-1920, 0, 1920, 1080], [-1920, 0, 1920, 1040])
        let screens = [primary, right, left]
        #expect(WindowFrame.pickVisibleArea(rect: [2100, 200, 600, 400], screens: screens) == right.1)
        #expect(WindowFrame.pickVisibleArea(rect: [-1200, 100, 600, 400], screens: screens) == left.1)
        #expect(WindowFrame.pickVisibleArea(rect: [1800, 100, 600, 400], screens: screens) == right.1)
        #expect(WindowFrame.pickVisibleArea(rect: [5000, 200, 400, 300], screens: screens) == right.1)
        #expect(WindowFrame.pickVisibleArea(rect: [100, 100, 400, 300], screens: []) == nil)
        for anchor: ResizeAnchor in [.topLeft, .top, .topRight, .left, .center, .right, .bottomLeft, .bottom, .bottomRight] {
            let target = WindowFrame.target(current: [200, 100, 400, 300], origin: (-100, 700), outer: (600, 400),
                                            center: false, visible: primary.1, anchor: anchor)
            #expect(target == [0, 632, 600, 400])
        }
    }

    @Test func snappedMoveTracksAllEdgesWithinHalfAPixelAndRetargetsWithVelocity() {
        let start: [Float] = [100, 100, 400, 300]
        let end: [Float] = [700, 400, 800, 600]
        let anim = WindowFrameAnim.retarget(previous: nil, spring: MotionTokens.DEFAULT, now: 0, from: start, to: end)
            .withMeta(notify: true, explicitOrigin: true)
        #expect(anim.notify && anim.explicitOrigin && !anim.isDone(at: 0))
        for scale: Float in [1, 2] {
            let tolerance = 0.5 / scale + 1e-4
            var landed = false
            for step in 0..<480 {
                let time = Double(step) / 120
                let raw = anim.sample(at: time).position
                let rect = anim.snapRect(raw, scale: scale, anchor: .bottomRight)
                for axis in 0..<2 {
                    #expect(abs(rect[axis] - raw[axis]) <= tolerance)
                    #expect(abs((rect[axis] + rect[axis + 2]) - (raw[axis] + raw[axis + 2])) <= tolerance)
                }
                if anim.isDone(at: time) { landed = true; #expect(rect == end); break }
            }
            #expect(landed)
        }
        let before = anim.sample(at: 0.08)
        #expect(before.velocity.allSatisfy { $0 > 1 })
        let retarget = WindowFrameAnim.retarget(
            previous: anim, spring: MotionTokens.DEFAULT, now: 0.08, from: start, to: [200, 150, 500, 350]
        )
        let after = retarget.sample(at: 0.08)
        for axis in 0..<4 {
            #expect(abs(before.position[axis] - after.position[axis]) < 1e-3)
            #expect(abs(before.velocity[axis] - after.velocity[axis]) < 1e-2)
        }
    }

    @Test func chromeConversionAndOuterSizeSanitization() {
        let mac: [Float] = [0, 28, 0, 0], win: [Float] = [8, 31, 8, 8]
        let macFrame = WindowFrame.outerRectFromInsets(content: [100, 100, 400, 300], insets: mac)
        let winFrame = WindowFrame.outerRectFromInsets(content: [-500, -200, 640, 480], insets: win)
        #expect(macFrame == [100, 72, 400, 328])
        #expect(winFrame == [-508, -231, 656, 519])
        #expect(WindowFrame.contentRectFromInsets(outer: macFrame, insets: mac) == [100, 100, 400, 300])
        #expect(WindowFrame.contentRectFromInsets(outer: winFrame, insets: win) == [-500, -200, 640, 480])
        #expect(WindowFrame.topDownToAppKitRect(primaryHeight: 900, position: (-200, 15), size: (100, 80))
            == [-200, 805, 100, 80])
        let logical = WindowFrame.physicalOuterSizeToLogical((800, 600), scale: 2)
        #expect(logical.0 == 400 && logical.1 == 300)
        let usable = WindowFrame.outerToInnerLogicalSize(requestedOuter: (500, 400), currentOuter: (812, 678),
            currentInner: (800, 600), scale: 2, min: (10, 10), max: nil)
        #expect(usable.0 == 494 && usable.1 == 361)
        #expect(WindowFrame.sanitizeScale(.nan) == 1 && WindowFrame.sanitizeScale(0) == 1)
    }

    @Test func outerFrameUsesPhysicalPixelsAtTheCurrentDpi() {
        let negative = WindowFrame.physicalOuterFrame(position: (-400, 80), size: (800, 600), scale: 1.5)
        #expect(negative.x == -600 && negative.y == 120)
        #expect(negative.width == 1200 && negative.height == 900)
        let tiny = WindowFrame.physicalOuterFrame(position: (10, 20), size: (0.1, 0.2), scale: 0)
        #expect(tiny.x == 10 && tiny.y == 20)
        #expect(tiny.width == 1 && tiny.height == 1)
        let large = WindowFrame.physicalOuterFrame(position: (-1e20, 16_777_217), size: (1e30, 1), scale: 1)
        #expect(large.x == .min && large.y == 16_777_217 && large.width == .max)
    }

    @Test func outerFrameOrdersAQueuedJumpAndZoomHandlesCustomChrome() {
        let handle = WindowHandle(key: "main")
        #expect(handle.outerSize() == nil)
        handle.setOuterFrame((.nan, 0), (400, 300))
        handle.setOuterFrame((0, 0), (400, 0))
        #expect(!handle.headlessPending)
        handle.setOuterFrame((-200, 40), (400, 300))
        handle.zoom()
        #expect(handle.takeHeadless().map(\.request) == [.setOuterFrame(x: -200, y: 40, width: 400, height: 300), .zoom])
        for panel in [false, true] {
            for visible in [false, true] {
                let action = WindowFrame.macOSZoomAction(
                    isPanel: panel, titled: true, resizable: true, fullScreen: false, zoomButtonVisible: visible,
                    zoomButtonEnabled: true
                )
                #expect(action == (panel ? .ignore : (visible ? .performZoom : .zoom)))
            }
        }
    }
}
