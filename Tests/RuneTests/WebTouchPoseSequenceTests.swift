// crates/rune/src/platform/web_math/present_tests.rs
import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Browser touch presentation on a deterministic clock")
struct WebTouchPoseSequenceTests {
    @MainActor
    private struct Browser {
        let runtime: Runtime<Int>
        let session: WebBrowserSession

        init(pressable: Bool = true, webImage: Bool = false) {
            let spec = AppSpec(size: Vec2(320, 240), state: 0) { _, _ in
                var rows: [El<Int>] = (0..<40).map { index in
                    let row: El<Int> = el().key("row-\(index)").size(320, 28).shrink(0)
                        .bg(index.isMultiple(of: 2) ? .black : .white)
                    return pressable ? row.onPress { $0 += 1 } : row
                }
                if webImage {
                    rows.append(el().key("dom-web-image").size(320, 28).shrink(0).webImage("photo.png"))
                }
                let layer = RetainedLayerSpec(id: 1).withScroll(.vertical(.vertical(0, 880), initialY: 0))
                return el().sizeFull().child(col().key("scroll-host").size(320, 240)
                    .scroll().children(rows).retainedLayer(layer))
            }
            let host = WebAppHost(spec: spec)
            runtime = host.runtime
            runtime.windowFocus(true)
            session = WebBrowserSession(host)
            session.enableGPUPose()
        }

        var poses: Int { Int(runtime.presentPoseTelemetry().poseOnlyFrames) }
        var offset: Double { runtime.scrollOffsetF64(forKey: "scroll-host")?.y ?? .nan }

        func frame(_ time: Double) throws {
            _ = try #require(try session.renderFrame(at: time))
            session.finishGPU(true)
        }

        func finger(_ event: String, _ y: Int, at time: Double, id: Int = 1) {
            let input = #"{"kind":"\#(event)","pointerType":"touch","pointerId":\#(id),"x":100,"y":\#(y)}"#
            _ = session.send(Data(input.utf8), at: time)
        }

        func begin() throws {
            try frame(0)
            #expect(!session.presentation.isPoseArmed())
            // A touch arriving in the same clock tick still needs a full
            // presentation, even if no animation time has passed.
            finger("pointerdown", 200, at: 0)
            #expect(session.presentation.touch == .full)
            #expect(runtime.touchPanViewport(finger: 1) == nil)
            try frame(0)
            #expect(poses == 0)
            finger("pointermove", 180, at: 0.01)
            #expect(session.presentation.touch == .full)
            #expect(runtime.touchPanViewport(finger: 1) != nil)
            try frame(0.01)
            #expect(session.presentation.isPoseArmed())
            #expect(poses == 0)
        }

        func lift(_ y: Int, at time: Double) throws {
            finger("pointerup", y, at: time)
            #expect(session.presentation.touch == .full)
            try frame(time + 0.016)
            #expect(session.presentation.isPoseArmed())
            #expect(runtime.touchCoastAnimating)
            #expect(runtime.state == 0)
        }
    }

    @Test func sameTickPressPanCoastCatchAndCancel() throws {
        let browser = Browser()
        try browser.begin()
        let panCommits = browser.runtime.viewCommitCount
        for tick in 1...5 {
            let time = 0.01 + Double(tick) * 0.01
            browser.finger("pointermove", 180 - 20 * tick, at: time)
            #expect(browser.session.presentation.touch == .scrollOnly)
            try browser.frame(time)
        }
        #expect(browser.poses == 5)
        #expect(browser.runtime.viewCommitCount == panCommits)
        #expect(abs(browser.offset - 120) < 0.001)
        try browser.lift(80, at: 0.065)
        let coastCommits = browser.runtime.viewCommitCount
        for tick in 1...4 {
            let before = browser.offset
            #expect(browser.session.presentation.touch == .untouched)
            try browser.frame(0.081 + Double(tick) * 0.016)
            #expect(browser.offset > before + 1)
        }
        #expect(browser.poses == 9)
        #expect(browser.runtime.viewCommitCount == coastCommits)
        for (kind, time) in [("pointerdown", 0.20), ("pointercancel", 0.21)] {
            browser.finger(kind, 120, at: time, id: 2)
            #expect(browser.session.presentation.touch == .full)
            try browser.frame(time)
            #expect(browser.poses == 9)
        }
        #expect(browser.runtime.state == 0)
    }

    @Test func competingPresenterRequiresAFullFrameWithoutFreezingMomentum() throws {
        let browser = Browser()
        try browser.begin()
        browser.finger("pointermove", 140, at: 0.02)
        try browser.frame(0.02)
        try browser.lift(140, at: 0.025)
        let bridge = try #require(browser.runtime.presentBridge)
        bridge.setPendingPoseWheel(true)
        do {
            try browser.runtime.canPoseOnlyFrame(allowTouchCoast: true)
            Issue.record("Concurrent presenter work must bypass the retained touch update")
        } catch {
            #expect(error == .unrelatedDirtyOrCommit)
        }
        let before = browser.offset, poses = browser.poses
        try browser.frame(0.057)
        #expect(browser.offset > before + 1)
        #expect(browser.poses == poses)
    }

    @Test func anOffscreenWebImagePreventsWheelArmingWithoutDisablingScroll() throws {
        let browser = Browser(pressable: false, webImage: true)
        try browser.frame(0)
        #expect(browser.runtime.presentBridge?.hasActiveLayers != true)
        let wheel = #"{"kind":"wheel","x":100,"y":100,"dx":0,"dy":24,"deltaMode":0}"#
        #expect(browser.session.send(Data(wheel.utf8), at: 0))
        try browser.frame(0)
        #expect(browser.offset > 0)
        #expect(browser.runtime.presentLayerContent(1) == nil)
        #expect(!browser.session.presentation.isPoseArmed())
        #expect(browser.poses == 0)
    }

    @Test func overscrollCannotReapplyTheLastProjection() throws {
        let browser = Browser(pressable: false)
        try browser.frame(0)
        let wheel = #"{"kind":"wheel","x":100,"y":100,"dx":0,"dy":20,"deltaMode":0}"#
        _ = browser.session.send(Data(wheel.utf8), at: 0)
        try browser.frame(0)
        #expect(browser.session.presentation.isPoseArmed())
        browser.finger("pointerdown", 50, at: 0, id: 3)
        try browser.frame(0)
        browser.finger("pointermove", 65, at: 0.01, id: 3)
        try browser.frame(0.01)
        let poses = browser.poses
        browser.finger("pointermove", 110, at: 0.02, id: 3)
        try browser.frame(0.02)
        #expect(browser.offset < 0)
        #expect(browser.poses == poses)
    }
}
