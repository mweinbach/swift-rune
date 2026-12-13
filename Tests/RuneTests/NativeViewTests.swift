import Testing
@testable import Rune
import RuneMotion

@Suite("Native view placements and responder handoff")
struct NativeViewTests {
    @Test @MainActor func slotIdentityAndNonOwningPlacements() throws {
        let first = NativeView(), other = NativeView()
        let copy = first
        #expect(first == copy)
        #expect(first != other)
        #expect(first.id != other.id)
        #expect(Set([copy, first, other]).count == 2)
        if !NativeView.isSupported {
            #expect(first.windowHandle() == nil)
            #expect(!first.isBacked && !first.inWindow && !first.hasSubviews)
        }
        var slot: NativeView? = NativeView()
        weak let weakSlot = slot
        let published = NativeViewDraw(id: NodeId(1), view: try #require(slot), rect: [1, 2, 3, 4])
        let stamp = published.stamp()
        slot = nil
        #expect(weakSlot == nil)
        #expect(published.view == nil)
        #expect(published.stamp() == stamp)
    }

    @Test func nativeViewInversionPreferenceParticipatesInThePlacementStamp() throws {
        let slot = NativeView()
        let rt = Runtime(state: true, viewport: Vec2(200, 100)) { ignore, _ in
            el().key("child").size(100, 50).nativeView(slot).ignoresInvertColors(ignore)
        }
        _ = rt.renderFrame(at: 0)
        let old = try #require(rt.nativeViews().first)
        #expect(NativeViewAppliedState(old, scale: 1).ignoresInvertColors)
        rt.update { value, _ in value = false }
        _ = rt.renderFrame(at: 0.1)
        let current = try #require(rt.nativeViews().first)
        #expect(!NativeViewAppliedState(current, scale: 1).ignoresInvertColors)
        #expect(current.stamp() != old.stamp())
    }

    @Test(arguments: [true, false])
    func publishesDevicePixelsWithClampedScale(_ native: Bool) throws {
        let slot = NativeView()
        let rt = Runtime<NativeView>(state: slot, viewport: Vec2(300, 200), pixelScale: 2) { state, _ in
            col().sizeFull().child(
                el().key("host").absolute(x: 12, y: 24).size(160, 80).rounded(14)
                    .continuousCorners().opacity(0.75).nativeView(state))
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        let draw = try #require(rt.nativeViews().first)
        #expect(draw.viewId == slot.id)
        #expect(draw.rect == [24, 48, 320, 160])
        #expect(draw.clip == nil)
        #expect(draw.radius == 28)
        #expect(draw.continuous)
        #expect(abs(draw.opacity - 0.75) < 0.0001)
        #expect(!draw.inert)
        #expect(draw.points(2).rect == [12, 24, 160, 80])
        #expect(draw.points(2).radius == 14)
        #expect(draw.points(0).rect.w.isFinite)
    }

    @Test func clippedHostKeepsFullSizeAndMovingContentOrigin() throws {
        let first = NativeView(), second = NativeView()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(220, 200), pixelScale: 1) { _, _ in
            col().sizeFull().child(
                col().key("vp").size(200, 80).absolute(x: 10, y: 20).scrollY()
                    .child(el().key("first").size(140, 100).shrink(0).nativeView(first))
                    .child(el().key("second").size(140, 100).shrink(0).nativeView(second)))
        }
        _ = rt.renderFrame(at: 0)
        #expect(rt.nativeViews().map(\.viewId) == [first.id])
        #expect(rt.nativeViews().first?.clip == [10, 20, 140, 80])
        rt.update(at: 0.05) { _, tx in tx.scrollToInstant("vp", x: 0, y: 50) }
        _ = rt.renderFrame(at: 0.05)
        #expect(rt.nativeViews().map(\.viewId) == [first.id, second.id])
        let draw = try #require(rt.nativeViews().first)
        let placed = NativeViewAppliedState(draw, scale: 1)
        #expect(placed.clipFrame == [10, 20, 140, 50])
        #expect(placed.innerFrame == [0, -50, 140, 100])
        rt.update(at: 0.1) { _, tx in tx.scrollToInstant("vp", x: 0, y: 120) }
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.nativeViews().map(\.viewId) == [second.id])
    }

    @Test(arguments: [false, true])
    func lastSlotWinsInPaintOrderAndModalHidesBackground(instant: Bool) throws {
        let a = NativeView(), b = NativeView(), modal = NativeView()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 160), pixelScale: 1) { phase, _ in
            var body: El<Int> = col().sizeFull().instantEntrances(instant)
            if phase < 3 {
                let background: El<Int> = col().inert(phase == 1)
                    .child(el().size(20, 20).nativeView(a))
                    .child(el().size(40, 20).nativeView(b))
                    .child(el().size(60, 20).nativeView(a))
                body = body.child(background)
            }
            if phase == 2 {
                body = body.child(col().absolute(x: 0, y: 0).size(160, 120).key("modal").modal()
                    .child(el().size(100, 80).nativeView(modal)))
            }
            return body
        }
        _ = rt.frame(at: 0)
        #expect(rt.nativeViews().map(\.viewId) == [a.id, b.id, a.id])
        #expect(NativeViewDraw.lastIndices(rt.nativeViews()) == [1, 2])
        rt.update(at: 0.1) { phase, _ in phase = 1 }
        _ = rt.frame(at: 0.1)
        #expect(rt.nativeViews().count == 3)
        #expect(rt.nativeViews().allSatisfy { $0.inert })
        rt.update(at: 0.2) { phase, _ in phase = 2 }
        _ = rt.frame(at: 0.2)
        // The modal blocks its background immediately, even when Swift’s
        // entrance animation starts the new slot fully transparent.
        if !instant {
            #expect(rt.nativeViews().isEmpty)
            _ = rt.frame(at: 0.216)
        }
        #expect(rt.nativeViews().map(\.viewId) == [modal.id])
        rt.update(at: 0.3) { phase, _ in phase = 3 }
        _ = rt.frame(at: 0.3)
        #expect(rt.nativeViews().isEmpty)
    }

    @Test func focusSequenceSuppressesOnlyConfirmedActiveHost() {
        let a = NativeView().id, b = NativeView().id
        var machine = NativeViewFocus()
        machine.nextEntryDir = .backward
        machine.reconcile(a, moved: true, keepEntry: false)
        #expect(machine.takeCommand() == .enter(view: a, dir: .backward, seq: 1))
        #expect(!machine.suppressesDefaultRing(a))
        machine.reconcile(b, moved: true, keepEntry: false)
        #expect(machine.takeCommand() == .enter(view: b, dir: .forward, seq: 2))
        #expect(machine.onEntered(a, seq: 1) == false)
        #expect(machine.onRefused(a, seq: 1) == false)
        #expect(machine.onEntered(b, seq: 2) == true)
        #expect(machine.onEntered(b, seq: 2) == false)
        #expect(machine.suppressesDefaultRing(b))
        machine.onClickedIn(a)
        #expect(machine.onRefused(b, seq: 2) == false)
        #expect(machine.owner == .hosted(view: a, confirmed: true))
        machine.reconcile(nil, moved: true, keepEntry: false)
        #expect(machine.takeCommand() == .reclaim(view: a))
        machine.reconcile(a, moved: false, keepEntry: true)
        #expect(machine.takeCommand() == nil)
    }

    @Test func tabAndClickMoveBetweenRuneAndOccupiedHosts() throws {
        let slot = NativeView()
        slot.updatePlacement(attached: true, occupied: true)
        let rt = Runtime<Int>(state: 0, viewport: Vec2(360, 120), pixelScale: 1) { phase, _ in
            row().sizeFull()
                .child(el().key("before").focusable().size(60, 20))
                .child(el().key("host").size(100, 80).nativeView(slot).inert(phase == 1))
                .child(el().key("after").focusable().size(60, 20))
        }
        rt.tabVisitsControls = true
        _ = rt.renderFrame(at: 0)
        #expect(rt.advanceTabFocus(backward: false))
        #expect(rt.focusedKey == "before")
        #expect(rt.advanceTabFocus(backward: false))
        #expect(rt.focusedKey == "host")
        guard case .enter(let id, .forward, let sequence) = rt.takeNativeViewFocusCommand() else {
            Issue.record("Expected forward entry into the native host")
            return
        }
        #expect(id == slot.id)
        rt.applyNativeViewFocusEvents([.entered(view: id, seq: sequence)], at: 0.05)
        #expect(rt.nativeViewState?.focus.suppressesDefaultRing(id) == true)
        slot.bind(rt.ensureNativeViews().inbox)
        slot.tabbedOut()
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.focusedKey == "after")
        #expect(rt.takeNativeViewFocusCommand() == .reclaim(view: id))
        #expect(rt.advanceTabFocus(backward: true))
        guard case .enter(_, .backward, let next) = rt.takeNativeViewFocusCommand() else {
            Issue.record("Expected reverse entry into the native host")
            return
        }
        rt.applyNativeViewFocusEvents([.refused(view: id, seq: next)], at: 0.15)
        #expect(rt.nativeViewState?.focus.owner == .rune)
        rt.applyNativeViewFocusEvents([.clickedIn(view: id)], at: 0.16)
        #expect(rt.focusedKey == "host")
        #expect(!rt.focusKeyboard)
        #expect(rt.takeNativeViewFocusCommand() == nil)
        rt.update(at: 0.2) { phase, _ in phase = 1 }
        _ = rt.renderFrame(at: 0.2)
        #expect(rt.takeNativeViewFocusCommand() == .reclaim(view: id))
        #expect(rt.focusedKey != "host")
    }
}
