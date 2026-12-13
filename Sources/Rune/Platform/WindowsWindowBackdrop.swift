#if os(Windows)
import CRuneWin32

private struct NativeWin32BackdropSeam: Win32BackdropSeam {
    func setSystemBackdrop(hwnd: Int, value: Int32) -> Int32 {
        rune_win_set_composition_attribute(UnsafeMutableRawPointer(bitPattern: hwnd), 38, value)
    }

    func setImmersiveDarkMode(hwnd: Int, dark: Bool) -> Int32 {
        rune_win_set_composition_attribute(UnsafeMutableRawPointer(bitPattern: hwnd), 20, dark ? 1 : 0)
    }

    func setNCRenderingPolicy(hwnd: Int, policy: Int32) -> Int32 {
        rune_win_set_composition_attribute(UnsafeMutableRawPointer(bitPattern: hwnd), 2, policy)
    }
}

/// Track the actual presenter. The first DXGI visual can appear after a CPU
/// frame, and switching alpha mode replaces it without changing the HWND.
final class WindowsWindowBackdrop {
    private typealias DWM = Win32SystemBackdrop
    private static let build = rune_win_os_build()
    private var tracker = DWM.BackdropTracker()
    private var epoch: UInt64 = 0
    private var surface: Int32 = -1
    private var paintingOnCPU = false
    private var dark: Bool?
    var frame = Win32SystemBackdrop.WindowFrameFlags()
    var forceReapply = true

    var waitingForVisual: Bool { surface == 1 || paintingOnCPU }

    func observe(_ window: OpaquePointer, cpu: Bool, dark: Bool) -> Bool {
        let surface = rune_win_backdrop_surface(window)
        let epoch = rune_win_dxgi_epoch(window)
        if epoch != self.epoch { forceReapply = true }
        guard forceReapply || self.surface != surface || paintingOnCPU != cpu || self.dark != dark else {
            return false
        }
        self.epoch = epoch
        self.surface = surface
        self.paintingOnCPU = cpu
        self.dark = dark
        return true
    }

    private func inputs(_ requested: WindowBackdrop, transparent: Bool) -> DWM.Inputs {
        let hasVisual = surface == 2 || surface == 3
        return DWM.Inputs(
            requested: requested, build: Self.build, transparent: transparent,
            swapchain: hasVisual ? .dxgiFromVisual : .dxgiFromHwnd,
            alphaMode: hasVisual ? (surface == 3 ? .preMultiplied : .opaque) : nil,
            cpuPainter: paintingOnCPU, deviceType: hasVisual ? .other : nil
        )
    }

    func supported(transparent: Bool) -> Set<WindowBackdrop> {
        DWM.hostSupportsDwm(inputs(.none, transparent: transparent)) ? [.mica, .micaAlt, .acrylic] : []
    }

    func synchronize(_ window: OpaquePointer, requested: WindowBackdrop, transparent: Bool) -> Win32SystemBackdrop.BackdropSync {
        guard let hwnd = rune_win_hwnd(window) else {
            return .init(active: .none, opaqueFallback: !frame.isOverlay && transparent && requested.isActive)
        }
        var seam = NativeWin32BackdropSeam()
        let forced = forceReapply
        forceReapply = false
        return tracker.sync(
            hwnd: Int(bitPattern: hwnd), inputs: inputs(requested, transparent: transparent),
            frame: frame, forceReapply: forced, dark: dark, seam: &seam
        )
    }
}
#endif
