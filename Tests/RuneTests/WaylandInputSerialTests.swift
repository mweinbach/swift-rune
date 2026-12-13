// SPDX-License-Identifier: MIT
import Testing
@testable import Rune

@Suite("Per-seat Wayland input serial ownership")
struct WaylandInputSerialTests {
    @Test func popupGrabsUseExactPressIncludingKeyboardButDragsNeverDo() {
        var state = WaylandSerial.State()
        func send(_ event: WaylandSerial.Event) {
            _ = WaylandSerial.step(state: &state, event: event)
        }
        send(.capabilities(seat: 1, pointer: true, touch: true, keyboard: true))
        send(.capabilities(seat: 2, pointer: true, touch: true, keyboard: true))
        send(.pointerButton(seat: 1, serial: 20, pressed: true))
        #expect(state.latestForSurface(7)?.serial == 20)
        #expect(state.latestPopupGrabForSurface(7) == nil)
        send(.pointerLeave(seat: 1, surface: 7))
        #expect(state.latestInput() == nil)
        send(.pointerEnter(seat: 1, surface: 7))
        send(.pointerButton(seat: 1, serial: 21, pressed: true))
        send(.pointerButton(seat: 1, serial: 22, pressed: false))
        #expect(state.latestInput()?.serial == 22)
        #expect(state.latestPopupGrabForSurface(7) == .init(seat: 1, serial: 21, kind: .pointer))
        send(.touchDown(seat: 1, surface: 7, id: 6, serial: .max))
        send(.touchUp(seat: 1, id: 6))
        send(.keyboardEnter(seat: 2, surface: 7))
        send(.keyboardKey(seat: 2, serial: 0, pressed: true))
        send(.keyboardKey(seat: 2, serial: 1, pressed: false))
        #expect(state.latestPopupGrabForSurface(7) == .init(seat: 2, serial: 0, kind: .keyboard))
        #expect(state.latestForSurface(7) == .init(seat: 1, serial: .max, kind: .touch))
        #expect(state.latestActivationInput()?.serial == 1)
        #expect(state.latestPopupGrabForSurface(8) == nil)
        send(.keyboardLeave(seat: 2, surface: 8))
        #expect(state.latestPopupGrabForSurface(7)?.kind == .keyboard)
        send(.windowFocusLost(surface: 7))
        #expect(state.latestPopupGrabForSurface(7)?.kind == .touch)
        send(.capabilities(seat: 1, pointer: true, touch: false, keyboard: true))
        #expect(state.latestPopupGrabForSurface(7)?.kind == .pointer)
        send(.surfaceDestroyed(surface: 7))
        #expect(state.latestPopupGrabForSurface(7) == nil)
        #expect(state.latestForSurface(7) == nil)
    }

    @Test func capabilityLossLeaveDestroyAndSeatRemovalRetireKeyboardPresses() {
        for event in [WaylandSerial.Event.keyboardLeave(seat: 8, surface: 90),
                      .surfaceDestroyed(surface: 90), .seatRemoved(seat: 8),
                      .capabilities(seat: 8, pointer: true, touch: true, keyboard: false)] {
            var state = WaylandSerial.State()
            let setup: [WaylandSerial.Event] = [
                .capabilities(seat: 8, pointer: true, touch: true, keyboard: true),
                .keyboardEnter(seat: 8, surface: 90), .keyboardKey(seat: 8, serial: 101, pressed: true)
            ]
            #expect(state.drainPendingAndRead(surface: 90, pending: setup) == nil)
            #expect(state.latestPopupGrabForSurface(90)?.serial == 101)
            _ = WaylandSerial.step(state: &state, event: event)
            #expect(state.latestPopupGrabForSurface(90) == nil)
            #expect(state.latestActivationInput() == nil)
        }
    }
}
