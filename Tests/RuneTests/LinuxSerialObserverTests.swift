// crates/rune/src/platform/wayland/serial/wire.rs
#if os(Linux)
import CRuneLinux
import Testing
@testable import Rune

@Suite("Wayland seat callback bridge")
struct LinuxSerialObserverTests {
    private final class Driver {
        let observer = LinuxSerialObserver()

        @discardableResult
        func send(_ event: RuneLinuxSerialEvent, _ seat: UInt32 = 0, surface: UInt32 = 0,
                  value: UInt32 = 0, down: Bool = false) -> RuneLinuxSerialValue? {
            var result = RuneLinuxSerialValue()
            let ok = LinuxSerialObserver.observe(Unmanaged.passUnretained(observer).toOpaque(),
                                                  event, seat, surface, value, down, &result)
            return ok ? result : nil
        }
    }

    @Test func keyReleaseActivatesButOnlyPressAuthorizesItsOwnPopup() {
        let wire = Driver()
        wire.send(RuneSerialSeatAdded, 2)
        wire.send(RuneSerialCapabilities, 2, value: 2)
        wire.send(RuneSerialKeyboardEnter, 2, surface: 14)
        wire.send(RuneSerialKey, 2, value: .max, down: true)
        wire.send(RuneSerialKey, 2, value: 0)
        #expect(wire.send(RuneSerialActivation)?.serial == 0)
        #expect(wire.send(RuneSerialActivation)?.surface == 14)
        #expect(wire.send(RuneSerialGrab, surface: 17) == nil)
        let grab = wire.send(RuneSerialGrab, surface: 14)
        #expect(grab?.serial == .max)
        #expect(grab?.kind == RunePopupKeyboard)
        wire.send(RuneSerialFocusLost, surface: 17)
        #expect(wire.send(RuneSerialActivation)?.seat == 2)
        wire.send(RuneSerialFocusLost, surface: 14)
        #expect(wire.send(RuneSerialGrab, surface: 14) == nil)
        #expect(wire.send(RuneSerialActivation) == nil)
        // A compositor need not send enter when a new keyboard is bound.
        wire.send(RuneSerialKey, 2, value: 10, down: true)
        #expect(wire.send(RuneSerialActivation)?.surface == 0)
        #expect(wire.send(RuneSerialGrab, surface: 14) == nil)
        wire.send(RuneSerialKeyboardLeave, 2, surface: 14)
        #expect(wire.send(RuneSerialActivation) == nil)
    }

    @Test func seatAndDeviceRemovalFallBackInObservationOrder() {
        let wire = Driver()
        for seat: UInt32 in [3, 4] {
            wire.send(RuneSerialSeatAdded, seat)
            wire.send(RuneSerialCapabilities, seat, value: 7)
        }
        wire.send(RuneSerialPointerEnter, 3, surface: 7)
        wire.send(RuneSerialButton, 3, value: 501, down: true)
        wire.send(RuneSerialButton, 3, value: 502)
        wire.send(RuneSerialTouchDown, 4, surface: 7, value: 11)
        #expect(wire.send(RuneSerialGrab, surface: 7)?.kind == RunePopupTouch)
        #expect(wire.send(RuneSerialActivation)?.seat == 4)
        wire.send(RuneSerialCapabilities, 4, value: 3)
        #expect(wire.send(RuneSerialActivation)?.serial == 502)
        #expect(wire.send(RuneSerialGrab, surface: 7)?.serial == 501)
        wire.send(RuneSerialPointerLeave, 3, surface: 7)
        #expect(wire.send(RuneSerialActivation) == nil)
        #expect(wire.send(RuneSerialGrab, surface: 7)?.kind == RunePopupPointer)
        wire.send(RuneSerialSurfaceDestroyed, surface: 7)
        #expect(wire.send(RuneSerialGrab, surface: 7) == nil)
        wire.send(RuneSerialTouchDown, 3, surface: 8, value: 46)
        wire.send(RuneSerialSeatRemoved, 3)
        #expect(wire.observer.seatRemoval?.seat == 3)
        #expect(wire.observer.seatRemoval?.epoch == 1)
        #expect(wire.send(RuneSerialActivation) == nil)
        #expect(wire.send(RuneSerialGrab, surface: 8) == nil)
    }
}
#endif
