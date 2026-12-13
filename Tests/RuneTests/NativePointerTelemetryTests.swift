import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Native pointer adapters")
struct NativePointerTelemetryTests {
    @Test func windowsMasksGuardAxesAndContactBounds() {
        let pen = Win32TouchInput.pen(id: 7, flags: 3, mask: 15, pressure: 512,
                                      rotation: 450, tiltX: 120, tiltY: -70)
        #expect(pen == .pen(7, PointerMetrics(pressure: 0.5, tiltX: 90, tiltY: -70,
                                            twist: 90, eraser: true, barrel: true)))
        let fallback = Win32TouchInput.pen(id: 5, flags: 4, mask: 0, pressure: 500,
                                           rotation: 45, tiltX: 65, tiltY: 22, fallbackPressure: 0.1)
        #expect(fallback == .pen(5, PointerMetrics(pressure: 0.1, eraser: true)))
        let finger = Win32TouchInput.touch(id: 10, mask: 5, width: 48, height: 36,
                                            pressure: 2048, inputScale: 2)
        #expect(finger == .touch(10, PointerMetrics(pressure: 1, contactSize: Vec2(24, 18))))
        let missing = Win32TouchInput.touch(id: 11, mask: 1, width: 12, height: -1, pressure: 512,
                                             fallbackPressure: .nan, inputScale: 1)
        #expect(missing == .touch(11))
    }

    @Test func pencilRollRadiusAndCancellation() {
        let raw = IOSTouchTelemetry(rawType: 2, force: 3, maxForce: 4, altitudeRadians: .pi / 4,
                                    azimuthRadians: 0, rollRadians: -.pi / 2, majorRadius: 1.25)
        let sample = raw.sample(id: 8)
        #expect(sample.kind == .pen && sample.id == 8)
        #expect(sample.metrics?.contactSize == Vec2(2.5, 2.5))
        #expect(abs((sample.metrics?.twist ?? 0) - 270) < 0.001)
        #expect(abs((sample.metrics?.tiltX ?? 0) - 45) < 0.001)
        #expect(sample.metrics?.pressure == 0.75)
        #expect(IOSTouchTelemetry(rawType: 3, force: 4, maxForce: 4).sample(id: 2) == .init(id: 2))
        #expect(IOSTouchTelemetry(rawType: 0, force: .nan, maxForce: 0).sample(id: 4) == .touch(4))
        #expect(IOSTouchTelemetry(rawType: 2).sample(id: 8) == .pen(8, PointerMetrics()))
        var machine = IOSHostState()
        _ = IOSHostMachine.step(&machine, .windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: true, safeArea: .zero))
        let down = IOSHostMachine.step(&machine, .touch(id: 8, rawPhase: 0, x: 5, y: 6, timeSecs: 10, telemetry: raw))
        #expect(down.first == .touch(id: 8, phase: .started, x: 5, y: 6, timeSecs: 10, kind: .pen, metrics: sample.metrics))
        let effects = IOSHostMachine.step(&machine, .backgrounded)
        #expect(effects.contains(.touch(id: 8, phase: .cancelled, x: 0, y: 0, timeSecs: 0,
                                        kind: .pen, metrics: sample.metrics)))
        #expect(machine.activeSamples.isEmpty)
    }

    @Test func androidRotatedContactAndHover() {
        let raw = AndroidTouchTelemetry(toolType: 4, buttonState: 32, pressure: 0.6,
                                        tiltRadians: .pi / 4, orientationRadians: .pi / 2,
                                        touchMajorPx: 18, touchMinorPx: 6)
        let sample = raw.sample(id: 71, scale: 3)
        #expect(sample.kind == .pen && sample.id == 71)
        #expect(sample.metrics?.barrel == true && sample.metrics?.eraser == true)
        #expect(abs((sample.metrics?.contactSize?.x ?? 0) - 6) < 0.001)
        #expect(abs((sample.metrics?.contactSize?.y ?? 0) - 2) < 0.001)
        #expect(abs((sample.metrics?.tiltX ?? 0) - 45) < 0.001)
        #expect(AndroidTouchTelemetry(toolType: 2).sample(id: 2, scale: 1) == .pen(2, PointerMetrics()))
        #expect(AndroidTouchTelemetry(toolType: 3, pressure: 1).sample(id: 3, scale: 1) == .init(id: 3))
        #expect(AndroidTouchTelemetry(toolType: 0, pressure: -1).sample(id: 1, scale: 1) == .touch(1))
        var machine = AndroidMachineState()
        _ = AndroidMachine.step(&machine, event: .resumed)
        _ = AndroidMachine.step(&machine, event: .surfaceCreated(widthPx: 300, heightPx: 900, scale: 3, dark: false))
        let hover = AndroidMachine.step(&machine, event: .touch(action: AndroidTouch.actionHoverMove, flags: 0,
                                                                 pointerId: 71, xPx: 60, yPx: 90, timeMs: 100,
                                                                 telemetry: raw)).array
        #expect(hover.first == .pointerHover(id: 71, x: 20, y: 30, kind: .pen, metrics: sample.metrics))
        let leave = AndroidMachine.step(&machine, event: .touch(action: AndroidTouch.actionHoverExit, flags: 0,
                                                                 pointerId: 71, xPx: 60, yPx: 90, timeMs: 122,
                                                                 telemetry: raw)).array
        #expect(leave.first == .pointerLeave)
        let ignored = AndroidMachine.step(&machine, event: .touch(action: AndroidTouch.actionHoverMove, flags: 0,
                                                                   pointerId: 71, xPx: 60, yPx: 90, timeMs: 123)).array
        #expect(ignored.isEmpty)
    }

    @Test func androidPalmRejectionCancelsPenWithoutTap() {
        struct Pad {
            var drags: [Drag] = []
            var taps = 0
            var moves: [PointerPress] = []
        }
        let rt = Runtime(state: Pad(), viewport: Vec2(100, 100), pixelScale: 2) { _, _ in
            el().size(100, 100)
                .onClick { $0.taps += 1 }
                .onPointerMove { state, press, _ in state.moves.append(press) }
                .onDrag { state, drag, _ in state.drags.append(drag) }
        }
        _ = rt.frame(at: 0)
        let raw = AndroidTouchTelemetry(toolType: 2, pressure: 0.45, touchMajorPx: 6)
        let sample = raw.sample(id: 42, scale: 2)
        for (i, action) in [AndroidMotionAction.hoverMove, .down, .up].enumerated() {
            let event = AndroidMotionEvent(action: action, pointerId: 42, xPx: 50, yPx: 100,
                                           flags: action == .up ? AndroidTouch.flagCanceled : 0, telemetry: raw)
            AndroidMotionTranslator.dispatch(event, to: rt, density: 2, at: 0.1 * Double(i + 1))
        }
        #expect(rt.state.moves.first?.telemetry == sample)
        #expect(rt.state.moves.first?.window == Vec2(25, 50))
        #expect(rt.state.drags.map(\.telemetry) == [sample, sample])
        #expect(rt.state.drags.last?.isCancelled == true)
        #expect(rt.state.taps == 0)
        #expect(!rt.touching() && !rt.pointerCaptured)
    }
}
