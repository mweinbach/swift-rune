import Foundation
import Testing
@testable import Rune

@Suite("Windows taskbar, capture and platform window preferences")
struct WindowsWindowOptionsTests {
    private var app: App<Int> {
        App("panel", size: Vec2(320, 200), init: { 0 }) { _, _ in text("panel") }
    }

    @Test func skipTaskbarIsIndependentOfAltTabAndFrame() {
        let options = WindowsWindowOptions.default
        #expect(options.excludeFromCapture == nil)
        #expect(!options.noActivate && !options.toolWindow && !options.skipTaskbar)
        #expect(options.undecoratedShadow == nil)
        let hidden = options.skipTaskbar()
        #expect(hidden.skipTaskbar && !hidden.toolWindow)
        let initial = Win32WindowOptionsSupport.wsExAppWindow | Win32WindowOptionsSupport.wsExLayered
        func style(_ value: WindowsWindowOptions) -> UInt32 {
            Win32WindowOptionsSupport.applyExStyle(
                current: initial, noActivate: value.noActivate, toolWindow: value.toolWindow)
        }
        #expect(style(hidden) == initial)
        let palette = hidden.noActivate().toolWindow().excludeFromCapture(true).undecoratedShadow(true)
        #expect(palette.skipTaskbar && palette.toolWindow && palette.noActivate)
        #expect(style(palette) == Win32WindowOptionsSupport.wsExNoActivate
                | Win32WindowOptionsSupport.wsExToolWindow | Win32WindowOptionsSupport.wsExLayered)
        let cleared = palette.noActivate(false).toolWindow(false).skipTaskbar(false)
            .excludeFromCapture(false).undecoratedShadow(false)
        #expect(cleared == WindowsWindowOptions(excludeFromCapture: false, undecoratedShadow: false))
    }

    @Test func oldSettingsAndNewSettingsDecode() throws {
        let old = Data(#"{"toolWindow":true,"noActivate":false,"compositionTopmost":true}"#.utf8)
        let decoded = try JSONDecoder().decode(WindowsWindowOptions.self, from: old)
        #expect(decoded == .default.toolWindow().compositionTopmost())
        let latest = decoded.skipTaskbar().excludeFromCapture(false)
        let bytes = try JSONEncoder().encode(latest)
        #expect(try JSONDecoder().decode(WindowsWindowOptions.self, from: bytes) == latest)
    }

    @Test func portableCaptureWinsInEitherBuilderOrderAndAfterReplacement() {
        let windows = WindowsWindowOptions.default.excludeFromCapture(true).skipTaskbar()
        let mac = MacWindowOptions().excludeFromCapture(true)
        let base = app.windowsWindow(windows).excludeFromCapture(false)
        #expect(base.windowsWindowValue == windows)
        #expect(base.excludeFromCaptureValue == false)
        let spec = AppWindowSpec(app: base).excludeFromCapture(false).windowsWindow(windows).macosWindow(mac)
        #expect(spec.windowsWindow == windows)
        #expect(spec.macosWindow == mac)
        #expect(spec.macosWindow.withPortableExclude(spec.excludeFromCaptureValue).excludeFromCapture == false)
        #expect(Win32WindowOptionsSupport.effectiveExcludeFromCapture(
            options: spec.windowsWindow, portable: spec.excludeFromCaptureValue) == false)
        #expect(Win32WindowOptionsSupport.effectiveExcludeFromCapture(options: windows, portable: nil) == true)
        #expect(Win32WindowOptionsSupport.effectiveExcludeFromCapture(options: .default, portable: nil) == nil)
        let reset = spec.options(WindowOptions())
        #expect(reset.windowsWindow == .default)
        #expect(reset.macosWindow == MacWindowOptions())
        #expect(reset.excludeFromCaptureValue == false)
        #expect(base.windowOptions(WindowOptions()).windowsWindowValue == .default)
    }

    @Test func repeatedPlatformBuildersAndLauncherKeepOtherFields() {
        let options = WindowOptions().windows { $0.undecoratedShadow(true).toolWindow() }
            .windows { $0.skipTaskbar() }.macos { $0.shadow(false) }.macos { $0.excludeFromCapture(true) }
        let configured = app.windowOptions(options)
        #expect(configured.windowsWindowValue == .default.undecoratedShadow(true).toolWindow().skipTaskbar())
        #expect(configured.macosWindowValue.excludeFromCapture == true)
        #expect(configured.macosWindowValue.shadow == false)
        let launcher = WindowOptions.launcherPanel().windows { $0.skipTaskbar().noActivate() }
        let spec = AppWindowSpec(app: app).options(launcher)
        #expect(spec.macosWindow.launcher && spec.macosWindow.nonactivatingPanel)
        #expect(spec.windowsWindow == .default.skipTaskbar().noActivate())
    }

    @Test func resizeEdgesAndTransientSettingsSurviveUnrelatedOptionChanges() {
        let options = WindowOptions().resizeEdges(.always).macos { $0.shadow(false) }
            .windows { $0.toolWindow() }.modal(true)
        let base = app.resizeEdges(.never).windowOptions(options)
        #expect(base.resizeEdgesValue == .always)
        #expect(base.transientSpec.modal == true)
        let spec = AppWindowSpec(app: base).transientFor(.waylandXdgForeign("parent"))
            .resizeEdges(.never).options(WindowOptions())
        #expect(spec.resizeEdgesValue == .never)
        #expect(spec.transient.modal == true && spec.transient.parent != nil)
        let reversed = WindowOptions().macos { $0.shadow(true) }
            .windows { $0.noActivate() }.resizeEdges(.auto)
        let changed = spec.options(reversed)
        #expect(changed.resizeEdgesValue == .auto)
        #expect(changed.windowsWindow.noActivate && changed.macosWindow.shadow == true)
        #expect(changed.transient == spec.transient)
        let shared = SharedWindowSpec<Int>("peer", title: "peer", size: Vec2(320, 200)) { _, _ in text("peer") }
            .transientFor(.waylandXdgForeign("peer-parent")).options(options).options(WindowOptions())
        #expect(shared.windowsWindow == .default)
        #expect(shared.resizeEdges == .always)
        #expect(shared.transient.modal == true && shared.transient.parent != nil)
    }
}

#if os(Windows) && canImport(CRuneWin32)
import WinSDK
import CRuneWin32
import RunePerf

extension WindowsWindowOptionsTests {
    @Test func windowAndMenuUseTheReportedWindowsBuild() {
        let reported = osVersion()?.build ?? 0
        #expect(rune_win_os_build() == reported)
        rune_win_menu_effects(-1, 0, 0)
        #expect(rune_win_os_build() == reported)
    }

    @MainActor
    @Test func inactiveMaximizeWaitsForShowAndClickLeavesFocusAlone() throws {
        let title = Array("Rune inactive".utf16) + [0]
        for passive in [false, true] {
            for shown in [false, true] {
                var error = [CChar](repeating: 0, count: 256)
                let window = try #require(rune_win_create_cpu(title, 320, 180, 0, 0, 0, &error, 256))
                defer { rune_win_destroy(window) }
                let hwnd = unsafeBitCast(try #require(rune_win_hwnd(window)), to: HWND.self)
                let previous = GetActiveWindow()
                let focus = GetFocus()
                let style = GetWindowLongW(hwnd, -20)
                var config = RuneWinOptions()
                config.no_activate = passive ? 1 : 0
                config.resizable = 1
                config.maximized = 1
                rune_win_configure(window, config)
                #expect(!IsWindowVisible(hwnd).boolValue && !IsZoomed(hwnd).boolValue)
                rune_win_start(window, nil, nil, passive ? 0 : 1, shown ? 1 : 0)
                #expect(IsWindowVisible(hwnd).boolValue == shown)
                #expect(IsZoomed(hwnd).boolValue == shown)
                if !shown { rune_win_show(window, 1) }
                #expect(IsWindowVisible(hwnd).boolValue && IsZoomed(hwnd).boolValue)
                #expect(GetActiveWindow() == previous && GetFocus() == focus)
                if passive {
                    // WM_MOUSEACTIVATE with a client left press.
                    #expect(SendMessageW(hwnd, 0x21, UInt(bitPattern: hwnd), (0x201 << 16) | 1) == 3)
                    _ = SendMessageW(hwnd, 0x201, 1, 0)
                    _ = SendMessageW(hwnd, 0x202, 0, 0)
                    #expect(GetActiveWindow() == previous && GetFocus() == focus)
                }
                rune_win_show(window, 0)
                rune_win_titlebar(window, 1)
                #expect(!IsZoomed(hwnd).boolValue && !IsWindowVisible(hwnd).boolValue)
                config.no_activate = 0
                config.maximized = 0
                rune_win_configure(window, config)
                rune_win_show(window, 1)
                #expect(!IsZoomed(hwnd).boolValue && GetWindowLongW(hwnd, -20) == style)
                var frame = RECT()
                #expect(GetWindowRect(hwnd, &frame).boolValue)
                rune_win_toggle_fullscreen(window)
                #expect(GetWindowLongW(hwnd, -16) & 0x00CF_0000 == 0)
                #expect(GetWindowLongW(hwnd, -20) & 0x0002_0301 == 0)
                rune_win_toggle_fullscreen(window)
                var restored = RECT()
                #expect(GetWindowRect(hwnd, &restored).boolValue)
                #expect(EqualRect(&frame, &restored).boolValue)
                #expect(GetActiveWindow() == previous && GetFocus() == focus)
            }
        }
    }

    @MainActor
    @Test func hiddenHWNDKeepsIndependentStylesAcrossShellRestart() throws {
        var error = [CChar](repeating: 0, count: 256)
        let title = Array("Window preference test".utf16) + [0]
        let window = try #require(rune_win_create_cpu(title, 120, 90, 12, 9, 0, &error, 256))
        defer { rune_win_destroy(window) }
        let raw = try #require(rune_win_hwnd(window))
        let hwnd = unsafeBitCast(raw, to: HWND.self)
        func style() -> UInt32 { UInt32(bitPattern: GetWindowLongW(hwnd, -20)) }
        let initial = style()
        var config = RuneWinOptions()
        config.skip_taskbar = 1
        rune_win_configure(window, config)
        #expect(style() == initial)
        for message in ["TaskbarButtonCreated", "TaskbarCreated"] {
            let id = RegisterWindowMessageW(Array(message.utf16) + [0])
            #expect(id != 0)
            if id != 0 { _ = SendMessageW(hwnd, id, 0, 0) }
            #expect(style() == initial)
        }
        config.no_activate = 1
        config.tool_window = 1
        config.capture_exclusion = 1
        rune_win_configure(window, config)
        #expect(style() == Win32WindowOptionsSupport.applyExStyle(
            current: initial, noActivate: true, toolWindow: true))
        if rune_win_overlay_exclude(window, 1) != 0 {
            var affinity: DWORD = 0
            #expect(GetWindowDisplayAffinity(hwnd, &affinity).boolValue)
            #expect(affinity != 0)
            #expect(rune_win_overlay_exclude(window, 0) != 0)
            #expect(GetWindowDisplayAffinity(hwnd, &affinity).boolValue)
            #expect(affinity == 0)
        }
        #expect(rune_win_set_skip_taskbar(nil, 1) == 0)
    }
}
#endif
