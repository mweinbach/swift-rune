import Foundation
import Rune

private func report(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

private final class ProbePass: Compositor {
    private let label: String
    private var reported = false
    func releaseGpu() {
        report("\(label) released-gpu")
    }
    init(_ label: String) { self.label = label }
    func render(frame: CompositorFrame<Int>) {
        frame.drawUI()
        if !reported, frame.openGL != nil {
            reported = true
            report("\(label) OpenGL \(frame.pixelSize.width)x\(frame.pixelSize.height)")
        }
    }
}

private final class Controls: @unchecked Sendable {
    // Accessed on the host thread, including each AppHandle.update callback.
    var overlay: OverlayHandle<Int>?

    func create(prewarm: Bool = false, xwayland: Bool = false) {
        let options = OverlayOptions(
            placement: .edge(.top, margin: 36),
            xwaylandInput: xwayland, keyPolicy: xwayland ? .none : .nonActivating,
            input: .regions, prewarm: prewarm, releaseGpuWhenHidden: !prewarm, interactive: true
        )
        overlay = OverlaySpec<Int>(
            name: "Rune overlay probe", size: Vec2(180, 100),
            options: options, makeState: { 0 }
        ) { clicks, _ in
            let hit: El<Int> = el().size(64, 36)
                .bg(clicks.isMultiple(of: 2) ? Color(r: 0, g: 1, b: 0) : Color(r: 1, g: 0, b: 1))
                .hit().role(.button).label("Overlay toggle")
                .onPointerDown { count, _, _ in
                    if count == 3 { report("drag-press") }
                }
                .dragOut { _ in
                    DragItem().text("Rune overlay drag").onImage { image in
                        report("drag-preview \(image.width)x\(image.height)")
                    }
                }
                .onDragOutEnd { _, outcome, _ in report("drag-answered \(outcome)") }
                .onClick { count, tx in
                    count += 1
                    if count == 1 {
                        tx.popupMenu(PopupMenu().item("open", "Open"), at: .point(90, 50)) { (_: inout Int, picked, _) in
                            report("popup-answered \(picked == nil)")
                        }
                    }
                    report("overlay-click \(count)")
                }
            return col().sizeFull().center().child(hit)
        }.configured(options).compositor(ProbePass(prewarm ? "hidden-pass" : "shown-pass")).onCreated { created in
            report("created \(String(describing: created.windowNumber))")
        }.makeHandle()
        if !prewarm { overlay?.show() }
    }

    func command(_ command: String) {
        switch command {
        case "create": create()
        case "unowned-lock-surface":
            // Deliberately request a role without calling lockSession. It must
            // fail without producing an ordinary window or locking the session.
            let options = OverlayOptions(placement: .fullDisplay, input: .all, interactive: true)
            overlay = OverlaySpec<Int>(name: "Unowned lock role", size: Vec2(180, 100),
                                      options: options, makeState: { 0 }) { _, _ in
                el().sizeFull().bg(.white)
            }.configured(options).wayland(.sessionLock).makeHandle()
            overlay?.show()
        case "xwayland": create(prewarm: true, xwayland: true)
        case "dock":
            let options = OverlayOptions(placement: .edge(.top, margin: 8),
                                         keyPolicy: .none, input: .none, contentSizing: .fitHeight)
            overlay = OverlaySpec<Int>(name: "Rune dock probe", size: Vec2(160, 80),
                                        options: options, makeState: { 2 }) { rows, _ in
                var stack: El<Int> = col().wFull()
                for _ in 0..<rows { stack = stack.child(el().wFull().h(22).bg(.white)) }
                return stack
            }.configured(options).spanEdge(true).spanInsets(9, 11)
                .onCreated { _ in report("dock-created") }.makeHandle()
            overlay?.show()
        case "grow": overlay?.update { rows in rows += 1 }
        case "span": overlay?.setSpanEdge(true)
        case "unspan": overlay?.setSpanEdge(false)
        case "insets": overlay?.setSpanInsets(24, 36)
        case "outside":
            let options = OverlayOptions(placement: .edge(.top, margin: 36), display: .primary,
                                         input: .all, interactive: true)
            overlay = OverlaySpec<Int>(name: "Rune outside panel", size: Vec2(180, 100),
                                       options: options, makeState: { 0 }) { _, _ in
                el().sizeFull().bg(.white).onClick { _, _ in report("panel-click") }
            }.configured(options).waylandLayer(.overlay)
                .outsideAllOutputs().outsideLayer(.top).outsideHoleFrame(.overlay)
                .outside("rune-test-outside") { count, button, _ in
                    count += 1
                    report("outside-click \(count) \(button)")
                }.makeHandle()
            overlay?.setOutside(OutsideArea(holes: [[20, 130, 48, 40]], bands: [16, 26, 18, 20]))
            overlay?.show()
        case "replace-outside":
            overlay?.setOutside(OutsideArea(holes: [[20, -64, 48, 40]], bands: [16, 26, 18, 20]))
        case "clear-outside":
            overlay?.setOutside(nil)
        case "prewarm": create(prewarm: true)
        case "hide":
            guard let overlay else { break }
            overlay.afterHidden { [weak overlay] in
                report("after-hidden first")
                overlay?.afterHidden { report("after-hidden nested") }
            }
            overlay.afterHidden { report("after-hidden second") }
            overlay.hide()
            overlay.afterHidden { report("after-hidden third") }
        case "fade-reopen":
            overlay?.afterHidden { report("after-fade") }
            overlay?.hide()
            overlay?.show()
        case "fade": overlay?.fadeOut(0.15)
        case "show": overlay?.show()
        case "none": overlay?.setInput(.none)
        case "all": overlay?.setInput(.all)
        case "regions": overlay?.setInput(.regions)
        case "bottom": overlay?.place(edge: .bottom, margin: 28)
        case "release": overlay = nil
        case "status":
            if let overlay {
                report("status \(overlay.availability.rawValue) \(overlay.surfaceDescription ?? "-") \(overlay.failure ?? "-")")
                let c = overlay.capabilities
                report("capabilities " + [c.placement, c.alwaysOnTop, c.clickThrough, c.nonactivatingKeys,
                                          c.globalPointer, c.captureExclusion, c.idleInhibit, c.shortcutsInhibit,
                                          c.outside].map(\.rawValue).joined(separator: " "))
                let surface = overlay.surfaceStats
                report("frame \(surface.pixelWidth) \(surface.pixelHeight) \(surface.frameCount)")
            }
        default: break
        }
        report("command \(command)")
    }
}

@main
enum OverlayProbe {
    static func main() {
        #if os(Linux)
        if CommandLine.arguments.dropFirst().first == "--private-headless-sway" {
            PrivateSessionLockProbe.run()
            return
        }
        #endif
        if let id = ProcessInfo.processInfo.environment["RUNE_OVERLAY_TEST_APP_ID"] {
            setAppId(id)
        }
        let controls = Controls()
        var app = App<Int>(
            title: "Rune overlay underlay", size: Vec2(800, 600), state: 0
        ) { _, _ in
            el().sizeFull().bg(Color(r: 0, g: 0, b: 1))
                .role(.button).label("Underlay toggle")
                .onClick { count, _ in
                    count += 1
                    report("underlay-click \(count)")
                }
        }.windowOptions(WindowOptions(
            hasShadow: false, borderless: true, position: (0, 0), physicalSize: (800, 600)
        ))
        let handle = app.handle()
        app = app.setup { _ in
            Thread.detachNewThread {
                while let command = readLine(), command != "quit" {
                    handle.update { _, _ in controls.command(command) }
                }
                handle.quit()
            }
        }
        RuneApp.runOrExit(app)
    }
}

#if os(Linux)
/// Exercise Swift's real lock/show ordering and cross-thread unlock wake.
/// This path runs only under Tests/Support/LinuxOverlay/session-lock.sh.
private final class PrivateSessionLockProbe: @unchecked Sendable {
    private let condition = NSCondition()
    private var events: [SessionLockEvent] = []
    private var drawn: Set<Int> = []
    private var refusedDuplicateLock = false
    private var refusedDuplicateSurface = false
    private var panels: [OverlayHandle<Int>] = []

    private final class LockPass: Compositor {
        weak var probe: PrivateSessionLockProbe?
        let index: Int
        init(_ probe: PrivateSessionLockProbe, _ index: Int) {
            self.probe = probe
            self.index = index
        }
        func render(frame: CompositorFrame<Int>) {
            precondition(frame.openGL != nil)
            precondition(frame.pixelSize.width == 1280 && frame.pixelSize.height == 720)
            frame.drawUI()
            guard let probe else { return }
            probe.record { probe.drawn.insert(index) }
        }
    }

    private func record(_ action: () -> Void) {
        condition.lock()
        action()
        condition.broadcast()
        condition.unlock()
    }

    private func begin(_ app: AppHandle<Int>) {
        precondition(sessionLockSupported())
        let session = app.lockSession { [self] event in
            record { events.append(event) }
            if event == .unlocked { app.quit() }
        }
        _ = app.lockSession { [self] event in
            record { refusedDuplicateLock = event == .unsupported(SessionLockReason.alreadyActive) }
        }
        for index in 0...2 {
            let options = OverlayOptions(placement: .fullDisplay, display: .index(index % 2),
                                         input: .all, interactive: true)
            let panel = OverlaySpec<Int>(name: "Private lock probe \(index)", size: Vec2(80, 50),
                                          options: options, makeState: { 0 }) { _, _ in
                el().sizeFull().bg(.white)
            }.configured(options).wayland(.sessionLock).compositor(LockPass(self, index))
                .onAvailability { [weak self] _, status, _ in
                    if index == 2 && status == .unavailable {
                        self?.record { self?.refusedDuplicateSurface = true }
                    }
                }.makeHandle()
            panels.append(panel)
            panel.show()
        }
        Thread.detachNewThread { [self] in
            let deadline = Date().addingTimeInterval(10)
            condition.lock()
            while events != [.locked] || drawn != [0, 1] || !refusedDuplicateLock || !refusedDuplicateSurface {
                if !condition.wait(until: deadline) {
                    fatalError("Session lock probe timed out. Events \(events), drawn \(drawn), duplicate lock \(refusedDuplicateLock), duplicate output \(refusedDuplicateSurface)")
                }
            }
            condition.unlock()
            precondition(session.isLocked)
            session.unlock()
        }
    }

    @MainActor static func run() {
        let env = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 3, let runtime = env["XDG_RUNTIME_DIR"],
              runtime == CommandLine.arguments[2], runtime.hasSuffix("/runtime"),
              env["WLR_BACKENDS"] == "headless", env["WLR_HEADLESS_OUTPUTS"] == "2",
              env["WLR_LIBINPUT_NO_DEVICES"] == "1", env["DISPLAY"] == nil, env["WAYLAND_SOCKET"] == nil,
              let display = env["WAYLAND_DISPLAY"], !display.contains("/"),
              env["SWAYSOCK"]?.hasPrefix(runtime + "/sway-ipc") == true
        else { fatalError("Run this probe only from session-lock.sh") }
        let probe = PrivateSessionLockProbe()
        var app = App<Int>(title: "Private lock probe", size: Vec2(80, 50), state: 0) { _, _ in
            el().sizeFull().bg(.white)
        }
        let handle = app.handle()
        app = app.onReady { _ in probe.begin(handle) }
        do { try app.run(arguments: []) } catch { fatalError("Private lock host failed: \(error)") }
        precondition(probe.events == [.locked, .unlocked])
        precondition(!sessionLockSupported())
        report("Swift lock: two output surfaces, duplicate requests refused, explicit unlock acknowledged")
    }
}
#endif
