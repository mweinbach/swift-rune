#if os(Windows)
import Foundation
import CRuneWin32

struct Win32VisualRecovery {
    struct CommitFailed: LocalizedError {
        var errorDescription: String? { "Windows couldn't commit the replacement presentation surface" }
    }

    private var recovery = Win32RebindRecovery()
    private var preferHwnd = false
    private var active = false

    /// A nil result preserves the current presentation target. A non-nil
    /// result indicates whether the next acquisition should prefer HWND.
    func replacement(_ native: RuneWinSurfaceCheck) -> Bool? {
        guard native.visual != 0 else { return native.handover_valid == 0 ? false : nil }
        let environment = ProcessInfo.processInfo.environment
        let preference = Dx12SwapchainKind.environmentOverride(environment["WGPU_DX12_PRESENTATION_SYSTEM"])
        let existing = Win32ReattachTarget.Existing(generation: native.generation,
            topmost: native.topmost != 0, valid: native.handover_valid != 0)
        let plan = Win32ReattachTarget.plan(mode: native.warp != 0 ? .software : .hardware,
            transparent: native.transparent != 0, policy: GpuAdapterPicker.envPolicy(env: environment),
            override: preference, kind: .dxgiFromVisual, existing: existing, lostTopmost: nil,
            desiredTopmost: native.desired_topmost != 0)
        switch plan {
        case .reuseHandover: return nil
        case .reconstructHandover: return false
        case .warpHwndFallback, .plainHwnd: return true
        }
    }

    mutating func invalidate(preferHwnd: Bool) {
        if active { return }
        self.preferHwnd = preferHwnd
        recovery.invalidate()
        active = true
    }

    /// Only charge an attempt when a real acquisition will be performed.
    /// WGL keeps the same adapter for surface-only recovery.
    mutating func begin(_ window: OpaquePointer, now: Double, policy: GpuLossPolicy) throws -> Int32? {
        guard recovery.pending else { return nil }
        if let deadline = recovery.deadline, now < deadline { return delay(until: deadline, now: now) }
        guard let step = recovery.retry(at: now, policy: policy, fallback: GpuAdapterPicker.envPolicy(),
                                        softwareAvailable: false) else { return nil }
        if step == .giveUp { throw CommitFailed() }
        rune_win_invalidate_visual(window, preferHwnd ? 1 : 0)
        return nil
    }

    mutating func failed(now: Double, policy: GpuLossPolicy) -> Int32? {
        guard active && recovery.retries.mode != nil else { return nil }
        switch recovery.commitFailed(at: now, policy: policy, fallback: GpuAdapterPicker.envPolicy(),
                                     softwareAvailable: false) {
        case .retryAt(let deadline): return delay(until: deadline, now: now)
        case .retryNow: return 1
        case .latchTerminal: return nil
        }
    }

    mutating func presented() {
        guard active else { return }
        recovery.presented()
        active = false
    }

    private func delay(until deadline: Double, now: Double) -> Int32 {
        Int32(max(1, min(Double(Int32.max), ceil((deadline - now) * 1000))))
    }
}
#endif
