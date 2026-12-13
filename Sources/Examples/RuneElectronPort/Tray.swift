import Foundation
import Rune

/// Installed once after the first native draw. Menu events may arrive on a
/// backend thread, so the model is only accessed through AppHandle.update.
final class ElectronTray: @unchecked Sendable {
    private let lock = NSLock()
    private var tray: SystemTray?
    private var quiet = false

    @MainActor
    func install(_ handle: AppHandle<Workspace>, secondary: WindowHandle) {
        guard lock.withLock({ tray == nil }) else { return }
        let spec = TraySpec(id: electronAppID, title: "Electron Port",
                            tooltip: "Electron Port — click to open main window",
                            icon: trayIcon(quiet: false), menu: trayMenu(quiet: false))
        let system = SystemTray(spec: spec) { [weak self] event in
            switch event {
            case .activate(let token):
                if let token { handle.activate(token) } else { handle.open() }
            case .menu("show-main"): handle.open()
            case .menu("show-secondary"): secondary.open()
            case .menu("quiet"):
                guard let self else { return }
                let (next, current) = self.lock.withLock {
                    self.quiet.toggle()
                    return (self.quiet, self.tray)
                }
                do { try current?.setIcon(trayIcon(quiet: next)) }
                catch { RuneStandardIO.error("electron-port: tray icon failed: \(error)\n") }
                current?.setMenu(trayMenu(quiet: next))
                handle.update { state, _ in
                    state.quietMode = next
                    state.status = "Quiet mode \(next ? "enabled" : "disabled") from tray"
                }
            case .menu("notify"):
                handle.update { state, tx in triggerBackgroundNotification(&state, WindowSlot(tx.windowKey)) }
            case .menu("quit"): handle.quit()
            default: break
            }
        }
        lock.withLock { tray = system }
        if case .failure(let error) = system.showNative() {
            RuneStandardIO.error("electron-port: tray unavailable: \(error)\n")
        }
    }

    @MainActor
    func remove() {
        let active = lock.withLock {
            defer { tray = nil }
            return tray
        }
        active?.removeNative()
    }
}

func trayMenu(quiet: Bool) -> [TrayItem] {
    [
        .action(id: "show-main", label: "Show Main Window"),
        .action(id: "show-secondary", label: "Show Secondary Window"),
        .separator,
        .check(id: "quiet", label: "Quiet Mode", checked: quiet),
        .action(id: "notify", label: "Post Notification"),
        .separator,
        .action(id: "quit", label: "Quit"),
    ]
}

func trayIcon(quiet: Bool) -> TrayIcon {
    let size = 32
    let center = Float(size - 1) * 0.5
    let rgb: [UInt8] = quiet ? [150, 165, 195] : [240, 240, 240]
    var pixels = Data(capacity: size * size * 4)
    for y in 0..<size {
        for x in 0..<size {
            let dx = Float(x) - center, dy = Float(y) - center
            let distance = (dx * dx + dy * dy).squareRoot()
            let ring = 1.4 - abs(distance - 9.5)
            let dot: Float = quiet ? 0 : 3.2 - distance
            let coverage = min(1, max(0, ring, dot))
            pixels.append(contentsOf: rgb)
            pixels.append(UInt8((coverage * 255).rounded()))
        }
    }
    return TrayIcon(width: UInt32(size), height: UInt32(size), rgba: pixels, isTemplate: !quiet)
}
