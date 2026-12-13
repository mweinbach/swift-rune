// crates/rune/src/input/host_events/ime_win32_tests.rs
import Testing
@testable import Rune

@Suite("Windows input context activation")
struct WindowsImeActivationTests {
    typealias Host = LayerShellTextInput
    let caret: [Float] = [12, 20, 2, 18]

    @Test func ordinaryFieldHopsKeepTheInputContextWarmWithoutEnablingIdleComposition() {
        var sync = Host.HostImeSync()
        let cold = sync.step(reset: false, area: nil, secureFocus: false, focused: true, scale: 1, keepWarm: true)
        #expect(cold.setAllowed == nil && !sync.isOsAssociated)
        sync.parkFromDisabled()
        #expect(sync.isParked && !sync.isEnabled && sync.isOsAssociated)
        let first = sync.step(reset: true, area: caret, purpose: .terminal,
                              secureFocus: false, focused: true, scale: 1, keepWarm: true)
        #expect(first.setAllowed == nil && !first.cancel)
        #expect(sync.isEnabled && !sync.isParked)
        #expect(Host.imeOps(wasEnabled: true, step: first) == [.setPurpose(.terminal), .setCursorArea(caret)])
        let typed = sync.step(reset: false, area: caret, purpose: .terminal,
                              secureFocus: false, focused: true, scale: 1)
        #expect(Host.imeOps(wasEnabled: true, step: typed).isEmpty)
        let leave = sync.step(reset: true, area: nil, secureFocus: false, focused: true, scale: 1, keepWarm: true)
        #expect(sync.isParked && !sync.isEnabled && leave.cancel)
        #expect(Host.imeOps(wasEnabled: true, step: leave) == [.cancel])
        let next = sync.step(reset: true, area: caret, secureFocus: false, focused: true, scale: 1, keepWarm: true)
        #expect(next.setAllowed == nil && !next.cancel && next.cursorArea == caret)
        #expect(next.setPurpose == .normal)
    }

    @Test func secureFocusBlurAndImeLayoutsImmediatelyDetachParkedContexts() {
        for (secure, focus, warm) in [(true, true, true), (false, false, true), (false, true, false)] {
            var sync = Host.HostImeSync()
            sync.parkFromDisabled()
            let step = sync.step(reset: false, area: nil, secureFocus: secure,
                                 focused: focus, scale: 1, keepWarm: warm)
            #expect(!sync.isParked && !sync.isEnabled && !sync.isOsAssociated)
            #expect(Host.imeOps(wasEnabled: true, step: step) == [.setAllowed(false)])
        }
        var active = Host.HostImeSync()
        _ = active.step(reset: true, area: caret, secureFocus: false, focused: true, scale: 1)
        let password = active.step(reset: true, area: caret, secureFocus: true,
                                   focused: true, scale: 1, keepWarm: true)
        #expect(Host.imeOps(wasEnabled: true, step: password) == [.cancel, .setAllowed(false)])
        #expect(!active.isOsAssociated && password.cursorArea == nil)
    }

    @Test func nativeLayoutDetachmentBeforeNextFrameReassociatesOnFocus() {
        var sync = Host.HostImeSync()
        sync.parkFromDisabled()
        sync.noteOsDetached()
        #expect(!sync.isOsAssociated)
        let target = sync.step(reset: true, area: caret, secureFocus: false, focused: true, scale: 1)
        #expect(target.setAllowed == true && target.cursorArea == caret)
        #expect(Host.imeOps(wasEnabled: false, step: target) == [.cancel, .setAllowed(true), .setCursorArea(caret)])
        sync.noteOsDetached()
        #expect(sync.isEnabled)
    }

    @Test func cjkCaretMotionAtFractionalScaleDoesNotReassociate() {
        var sync = Host.HostImeSync()
        _ = sync.step(reset: true, area: caret, secureFocus: false, focused: true, scale: 1)
        for i in 0..<32 {
            var moved = caret
            moved[0] += Float(i) * 0.25
            let step = sync.step(reset: false, area: moved, secureFocus: false, focused: true,
                                 scale: 1.5, keepWarm: false)
            #expect(!step.cancel && step.setAllowed == nil && step.cursorArea == moved)
            #expect(Host.imeOps(wasEnabled: true, step: step) == [.setCursorArea(moved)])
        }
    }

    @Test func cjkClassificationUsesOnlyThePrimaryLangID() {
        for hkl: UInt64 in [0x0404, 0x0804, 0x0c04, 0x1004, 0x1404, 0x0411, 0x0412, 0xe001_0411, 0xffff_ffff_e001_0412] {
            #expect(Host.HostImeSync.windowsHklIsCjk(hkl))
        }
        for hkl: UInt64 in [0, 0x0409, 0x0809, 0x0407, 0x0419, 0x040d, 0xf001_0409] {
            #expect(!Host.HostImeSync.windowsHklIsCjk(hkl))
        }
    }
}
