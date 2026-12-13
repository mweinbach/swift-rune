import RuneMotion

#if os(Windows)
import CRuneWin32
#endif

/// Win32 pointer metadata. Keep the masks in one place so the main window
/// and owned popups interpret the same WM_POINTER sample identically.
extension Win32TouchInput {
    static func pen(
        id: UInt32, flags: UInt32, mask: UInt32, pressure: UInt32, rotation: UInt32,
        tiltX: Int32, tiltY: Int32, fallbackPressure: Float? = nil
    ) -> PointerTelemetry {
        let metrics = PointerMetrics(
            pressure: mask & 1 != 0 ? Float(pressure) / 1024 : fallbackPressure,
            tiltX: mask & 4 != 0 ? Float(tiltX) : 0,
            tiltY: mask & 8 != 0 ? Float(tiltY) : 0,
            twist: mask & 2 != 0 ? Float(rotation) : 0,
            eraser: flags & 6 != 0,
            barrel: flags & 1 != 0
        )
        return .pen(UInt64(id), metrics)
    }

    static func touch(
        id: UInt32, mask: UInt32, width: Int32, height: Int32, pressure: UInt32,
        fallbackPressure: Float? = nil, inputScale: Float
    ) -> PointerTelemetry {
        var metrics = PointerMetrics(pressure: mask & 4 != 0 ? Float(pressure) / 1024 : fallbackPressure)
        if mask & 1 != 0, width > 0, height > 0 {
            metrics = metrics.withContactSize(Float(width), Float(height)).dividingContactSize(by: inputScale)
        }
        return .touch(UInt64(id), metrics.isEmpty ? nil : metrics)
    }

    #if os(Windows)
    static func decode(_ event: RuneWinEvent, scale: Float) -> PointerTelemetry {
        if event.pen != 0 {
            return pen(id: event.value, flags: event.pen_flags, mask: event.pointer_mask,
                       pressure: event.pressure, rotation: event.rotation,
                       tiltX: event.tilt_x, tiltY: event.tilt_y)
        }
        return touch(id: event.value, mask: event.pointer_mask,
                     width: event.contact_width, height: event.contact_height,
                     pressure: event.pressure, inputScale: scale)
    }

    static func primaryPointer() -> PrimaryPointer {
        let m = rune_win_touch_metrics()
        let metrics = SystemTouchMetrics(maxTouches: m.max_touches, digitizer: m.digitizer,
                                    slateMode: m.slate_mode, mousePresent: m.mouse_present)
        return isTabletPosture(metrics) ? .touch : .hover
    }
    #endif
}
