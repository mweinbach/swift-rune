#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Traffic-light layout and window chrome")
struct MacTrafficLightTests {
    @Test func unevenWidthsMirrorAcrossTheParentAndReserveOnlyVisibleButtons() {
        let widths: [CGFloat] = [14, 13, 11]
        for right in [false, true] {
            let points = RuneTrafficLights.computeOrigins(
                x: 9, y: 7, pitch: 20, buttonWidths: widths, parentWidth: 200, rtl: right
            )
            #expect(points.map(\.x) == (right ? [177, 158, 140] : [9, 29, 49]))
            #expect(points.map(\.y) == [7, 7, 7])
            let rect = CGRect(origin: points[2], size: CGSize(width: widths[2], height: 14))
            for visible in [false, true] {
                for fullScreen in [false, true] {
                    for fullSize in [false, true] {
                        let inset = RuneTrafficLights.computeTitlebarInset(
                            windowWidth: 200, zoomFrameInWindow: rect, fullScreen: fullScreen,
                            fullSizeContent: fullSize, zoomHidden: !visible, rtl: right
                        )
                        #expect(inset == (visible && !fullScreen && fullSize ? 60 : 0))
                    }
                }
            }
        }
    }
}

#if os(macOS)
import AppKit
@preconcurrency import ObjectiveC

@MainActor @objc(RuneTrafficLightBaseProbe)
private class LayoutBaseProbe: NSView {
    @objc dynamic var sample = 0
    var baseCalls = 0
    override func layout() { baseCalls += 1 }
}
@MainActor @objc(RuneTrafficLightInheritedProbe)
private final class LayoutInheritedProbe: LayoutBaseProbe {}
@MainActor @objc(RuneTrafficLightOverrideProbe)
private final class LayoutOverrideProbe: LayoutBaseProbe {
    var childCalls = 0
    override func layout() { childCalls += 1; super.layout() }
}
@MainActor @objc(RuneTrafficLightKVOBeforeProbe)
private final class LayoutObservedBefore: LayoutBaseProbe {}
@MainActor @objc(RuneTrafficLightKVOAfterProbe)
private final class LayoutObservedAfter: LayoutBaseProbe {}

@MainActor
@Suite("AppKit titlebar layout hooks", .serialized)
struct MacTrafficLightLayoutHookTests {
    private func invoke(_ view: NSView) throws {
        let selector = #selector(NSView.layout)
        let cls: AnyClass = try #require(object_getClass(view))
        let method = try #require(class_getInstanceMethod(cls, selector))
        typealias Layout = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(method_getImplementation(method), to: Layout.self)(view, selector)
    }

    @Test func observationOrderPreservesDynamicClassAndRemoval() throws {
        for before in [true, false] {
            let view: LayoutBaseProbe = before ? LayoutObservedBefore() : LayoutObservedAfter()
            let native: AnyClass = try #require(object_getClass(view))
            if !before { RuneTrafficLights.hold(view) }
            let observer = view.observe(\.sample, options: [.new]) { _, _ in }
            let observed: AnyClass = try #require(object_getClass(view))
            RuneTrafficLights.hold(view)
            #expect(object_getClass(view) === observed)
            try invoke(view)
            #expect(view.baseCalls == 1)
            observer.invalidate()
            #expect(object_getClass(view) === native)
            try invoke(view)
            #expect(view.baseCalls == 2)
        }
    }

    @Test func inheritedAndOverridingViewsCallEachImplementationOnce() throws {
        let base = LayoutBaseProbe(), inherited = LayoutInheritedProbe(), child = LayoutOverrideProbe()
        RuneTrafficLights.hold(inherited)
        RuneTrafficLights.hold(child)
        RuneTrafficLights.hold(base)
        let method = try #require(class_getInstanceMethod(LayoutBaseProbe.self, #selector(NSView.layout)))
        let first = unsafeBitCast(method_getImplementation(method), to: UInt.self)
        RuneTrafficLights.hold(base)
        RuneTrafficLights.hold(LayoutBaseProbe())
        let second = unsafeBitCast(method_getImplementation(method), to: UInt.self)
        #expect(second == first)
        try invoke(base)
        try invoke(inherited)
        try invoke(child)
        #expect(base.baseCalls == 1 && inherited.baseCalls == 1)
        #expect(child.childCalls == 1 && child.baseCalls == 1)
    }
}
#endif
#endif
