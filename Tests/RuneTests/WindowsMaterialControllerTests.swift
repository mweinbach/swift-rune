import Testing
import RuneMotion
@testable import Rune

private final class MaterialTrace: WindowsMaterialSeam {
    private(set) var calls: [String] = []
    var availability = WindowsHostAvailability.available(build: WINDOWS_MIN_HOST_BACKDROP_BUILD)
    var failAt: String?
    private(set) var specs: [Int: WindowsVisualSpec] = [:]

    func clear() { calls.removeAll() }
    private func record(_ name: String) -> Result<Void, WindowsMaterialError> {
        calls.append(name)
        return failAt == name ? .failure(WindowsMaterialError(name)) : .success(())
    }

    func probeHost() -> WindowsHostAvailability {
        calls.append("probe")
        return availability
    }
    func setHandoverTopmost(hwnd: Int, topmost: Bool) -> Result<Void, WindowsMaterialError> {
        record(topmost ? "raise" : "lower")
    }
    func setHostBackdropBrush(hwnd: Int, enabled: Bool) -> Result<Void, WindowsMaterialError> {
        record(enabled ? "enable" : "disable")
    }
    func createTarget(hwnd: Int) -> Result<Void, WindowsMaterialError> { record("create") }
    func destroyTarget() { calls.append("destroy"); specs.removeAll() }
    func createVisual(slotId: Int) -> Result<Void, WindowsMaterialError> { record("add \(slotId)") }
    func updateVisual(slotId: Int, spec: WindowsVisualSpec) -> Result<Void, WindowsMaterialError> {
        specs[slotId] = spec
        return record("update \(slotId)")
    }
    func hideVisual(slotId: Int) -> Result<Void, WindowsMaterialError> {
        specs.removeValue(forKey: slotId)
        return record("hide \(slotId)")
    }
    func removeVisual(slotId: Int) { calls.append("remove \(slotId)"); specs.removeValue(forKey: slotId) }
    func commit() -> Result<Void, WindowsMaterialError> { record("commit") }
    func present() { calls.append("swap") }
}

@Suite("Windows material visual ownership and fallback")
struct WindowsMaterialControllerTests {
    @Test func overlayDiagnosticMatchesWindowsMaterialBooleanSpelling() {
        let key = "RUNE_WIN_OVERLAY_NO_LAYERED"
        #expect(!WindowsOverlayDiagnostics.omitLayered(in: [:]))
        for flag in ["1", "TRUE", "yes", " YES ", "\ntrue\n"] {
            #expect(WindowsOverlayDiagnostics.omitLayered(in: [key: flag]))
        }
        for flag in ["", "0", "True", "false", "no", "on", "2"] {
            #expect(!WindowsOverlayDiagnostics.omitLayered(in: [key: flag]))
        }
    }

    private func draw(_ id: Int) -> MaterialDraw {
        let x = Float(id) * 36
        return MaterialDraw(id: UInt64(id), material: .glass,
                            rect: MotionRect(left: x, top: 2, right: x + 32, bottom: 26),
                            radius: 20, continuous: true, opacity: 0.6)
    }

    static func verifyUnavailableHost(_ availability: WindowsHostAvailability) {
        var seam = MaterialTrace()
        seam.availability = availability
        let controller = WindowsMaterialController()
        for handle in [1, 2, 1] {
            let changed = controller.update(hwnd: handle, inputs: .init(), found: true, seam: &seam)
            #expect(!changed)
            #expect(controller.state == .hostUnavailable)
            #expect(controller.hostAvailability == availability)
            controller.onDeviceLoss(seam: &seam)
        }
        #expect(seam.calls == ["probe"])
    }

    @Test(arguments: [WindowsHostUnavailableReason.unsupportedBuild, .dwmCompositionDisabled("disabled"),
                      .dispatcherQueue("dispatcher"), .compositor("compositor"), .hostBackdropBrush("brush")])
    func hostFailureIsProbedOnlyOnce(_ reason: WindowsHostUnavailableReason) {
        Self.verifyUnavailableHost(.unavailable(build: 22000, reason: reason))
    }

    @Test func dormantAndNativeTransitionsStayOrderedAndDeduplicateFrames() throws {
        var seam = MaterialTrace()
        let controller = WindowsMaterialController(clip: .geometric)
        for input in [WindowsMaterialInputs(hasNativeViews: true), .init(cpuPainter: true),
                      .init(windowBackdrop: .mica), .init(effects: .init(remoteSession: true))] {
            let changed = controller.update(hwnd: 4, inputs: input, found: true, seam: &seam)
            #expect(!changed)
        }
        let empty = controller.update(hwnd: 4, inputs: .init(), found: false, seam: &seam)
        #expect(!empty)
        #expect(seam.calls.isEmpty)
        let changed = controller.update(hwnd: 4, inputs: .init(), found: true, seam: &seam)
        #expect(changed)
        #expect(seam.calls == ["probe", "raise", "create", "enable"])
        let trace = seam
        func swap(_ draws: [MaterialDraw], dark: Bool = false) -> [String] {
            trace.clear()
            let presented = controller.present(draws: draws, dark: dark, seam: &seam, present: trace.present)
            #expect(presented)
            return trace.calls
        }
        let first = draw(1), second = draw(2), third = draw(3)
        #expect(swap([first, second, third]) == [
            "swap", "add 0", "update 0", "add 1", "update 1", "add 2", "update 2", "commit"
        ])
        let spec = try #require(trace.specs[1])
        #expect(spec.clip == .geometric && spec.offset == SIMD2<Float>(72, 2))
        #expect(spec.radius == 12 && spec.opacity == 0.6)
        #expect(swap([third, first, second]) == ["swap"])
        #expect(swap([second]) == ["swap", "hide 0", "hide 2", "remove 2", "commit"])
        #expect(swap([second, first]) == ["swap", "update 0", "commit"])
        #expect(swap([first, second], dark: true) == ["swap", "update 0", "update 1", "commit"])
        var tint = first
        tint.params = MaterialParams(tintOpacity: 0.14, saturation: 1.5)
        #expect(swap([tint, second], dark: true) == ["swap", "update 0", "commit"])
        #expect(swap([tint, second], dark: true) == ["swap"])
        seam.clear()
        let redraw = controller.onPolicyChanged(.init(energySaver: true), seam: &seam)
        #expect(redraw)
        #expect(seam.calls == ["destroy", "disable", "lower"])
        let resume = controller.onPolicyChanged(.enabled, seam: &seam)
        #expect(resume)
        let reactivated = controller.update(hwnd: 4, inputs: .init(), found: true, seam: &seam)
        #expect(reactivated)
        #expect(swap([]) == ["swap", "destroy", "disable", "lower"])
        #expect(!controller.isNative)
    }

    @Test(arguments: ["raise", "create", "enable", "add 0", "update 0", "commit", "hide 1"])
    func failuresRollbackLatchOnTheAffectedWindowAndRetryOnReplacement(_ failure: String) {
        var seam = MaterialTrace()
        seam.failAt = failure
        let controller = WindowsMaterialController()
        let started = controller.update(hwnd: 8, inputs: .init(), found: true, seam: &seam)
        if started {
            let initial = controller.present(draws: [draw(0), draw(1)], dark: false, seam: &seam, present: {})
            if failure == "hide 1" {
                #expect(initial)
                let hidden = controller.present(draws: [draw(0)], dark: false, seam: &seam, present: {})
                #expect(!hidden)
            } else {
                #expect(!initial)
            }
        }
        #expect(controller.state == .failed(hwnd: 8))
        #expect(seam.specs.isEmpty)
        if failure != "raise" { #expect(seam.calls.last == "lower") }
        seam.clear()
        seam.failAt = nil
        let latched = controller.update(hwnd: 8, inputs: .init(), found: true, seam: &seam)
        #expect(!latched)
        #expect(seam.calls.isEmpty)
        let replacement = controller.update(hwnd: 9, inputs: .init(), found: true, seam: &seam)
        #expect(replacement)
        #expect(seam.calls == ["raise", "create", "enable"])
        seam.clear()
        controller.onDeviceLoss(seam: &seam)
        #expect(seam.calls == ["destroy", "disable", "lower"])
        #expect(controller.state == .idle)
    }

    @Test func admissionCapsTheNativeSlotPool() {
        var seam = MaterialTrace()
        let controller = WindowsMaterialController()
        _ = controller.update(hwnd: 1, inputs: .init(), found: true, seam: &seam)
        let frames = (0...MAX_NATIVE_MATERIALS_CAP + 1).map(draw)
        let ok = controller.present(draws: frames, dark: false, seam: &seam, present: {})
        #expect(ok)
        #expect(seam.specs.count == MAX_NATIVE_MATERIALS_CAP)
    }
}
