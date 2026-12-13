#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
import Foundation
import Testing
@testable import Rune

@Suite("Linux CPU startup and OpenGL handover", .serialized)
struct LinuxCPUWindowTests {
    private func app(_ mode: CpuFirst) -> App<Int> {
        App(title: "Rune CPU window", size: Vec2(341, 213), state: 0) { state, cx in
            el().sizeFull().bg(cx.rendererKind() == .cpu ? .black : .white)
                .child(el().size(32, 27).bg(state % 2 == 0 ? .white : .black))
        }.windowOptions(WindowOptions(borderless: true)).cpuFirst(mode).srgbBlend(true).fontSmoothing(.classic)
    }

    @Test func windowPolicyRespectsExplicitBackendAndVisibility() {
        let input = app(.only)
        func opens(_ value: App<Int>, visible: Bool = true, required: Bool = false,
                   env: [String: String] = [:]) -> Bool {
            LinuxCPUWindow.opens(value, visible: visible, mode: value.cpuFirstMode,
                                 environment: env, requireGPU: required)
        }
        #expect(opens(input))
        #expect(!opens(app(.off)))
        #expect(!opens(app(.only).gpuLossPolicy(.terminal)))
        #expect(!opens(input, visible: false))
        #expect(!opens(input, required: true))
        #expect(!opens(input.srgbBlend(false)))
        #expect(!opens(input.fontSmoothing(.slug)))
        #expect(!opens(input.windowOptions(WindowOptions(transparent: true))))
        #expect(!opens(input.gpuBackend(.gl)))
        #expect(!opens(input, env: ["RUNE_GPU_BACKEND": "gl"]))
    }

    @Test func hardwareAndSoftwareLeasesReleaseIndependently() {
        let software = LinuxGPUWindowLease(.init(backend: .openGL, device: "llvmpipe (LLVM)"))
        withExtendedLifetime(software) {
            #expect(LinuxGPUWindowLease.deviceType == .cpu)
            let hardware = LinuxGPUWindowLease(.init(backend: .openGL, device: "Discrete GPU"))
            withExtendedLifetime(hardware) {
                #expect(LinuxGPUWindowLease.deviceType == .other)
                #expect(!LinuxCPUWindow.opens(app(.auto), visible: true, mode: .auto, environment: [:], requireGPU: false))
                #expect(LinuxCPUWindow.opens(app(.only), visible: true, mode: .only, environment: [:], requireGPU: false))
            }
        }
    }

    private static var native: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["RUNE_TEST_NATIVE_WINDOWS"] == "1" && env["RUNE_CPU_FIRST"] == nil
            && env["RUNE_GPU_BACKEND"] == nil
    }

    /// Process one native event and enqueue the normal host turn.
    @MainActor private func step(_ session: LinuxWindowSession<Int>, force: Bool = false) throws {
        var event = RuneLinuxEvent()
        let result = rune_linux_next_event(5, &event)
        defer { if result == 1 { rune_linux_free(event.text) } }
        try #require(result >= 0)
        var redraw = force
        if result == 1, event.windowID == rune_linux_id(session.window) {
            redraw = session.handleNativeEvent(event) || redraw
        }
        _ = try session.turn(redraw: redraw)
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func cpuAnimationWakeIsOneShotOnWaylandAndUsesATimerOnX11() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let session = try LinuxWindowSession(app: app(.only), parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        let callback = rune_linux_cpu_request_frame(session.window)
        #expect(callback == !rune_linux_is_x11())
        #expect(rune_linux_cpu_frame_pending(session.window) == callback)
        try step(session, force: true)
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while rune_linux_cpu_frame_pending(session.window) && ProcessInfo.processInfo.systemUptime < deadline {
            var event = RuneLinuxEvent()
            let status = rune_linux_next_event(10, &event)
            if status == 1 { rune_linux_free(event.text) }
            try #require(status >= 0)
        }
        #expect(!rune_linux_cpu_frame_pending(session.window))
        #expect(rune_linux_cpu_take_frame_wake(session.window) == callback)
        #expect(!rune_linux_cpu_take_frame_wake(session.window))
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func anExposureOnlyBypassesCoverWhileTheWindowIsMapped() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let session = try LinuxWindowSession(app: app(.only), parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        try step(session, force: true)
        let cpu = try #require(session.cpuBoot)
        let covered = WindowLife.shown(sight: .covered(WindowCover.system.rawValue))
        try #require(rune_linux_is_shown(session.window))
        var exposed = RuneLinuxEvent()
        exposed.kind = RuneLinuxExposed
        exposed.windowID = rune_linux_id(session.window)
        _ = session.handleNativeEvent(exposed)
        #expect(cpu.canSubmit(covered, mapped: rune_linux_is_shown(session.window)))

        // An older Expose can arrive after the native unmap and before
        // the visibility event changes the upstream window life.
        rune_linux_hide(session.window)
        try #require(!rune_linux_is_shown(session.window))
        _ = session.handleNativeEvent(exposed)
        #expect(!cpu.canSubmit(covered, mapped: rune_linux_is_shown(session.window)))
        #expect(!cpu.canSubmit(.shown(sight: .seen), mapped: rune_linux_is_shown(session.window)))
    }

    private func haloApp(_ mode: CpuFirst, masked: Bool = false) -> App<Int> {
        App(title: "Warm frame", size: Vec2(341, 213), state: 0) { _, _ in
            let halo: El<Int> = el().size(48, 32).key("halo").bg(.black).blur(3)
            return el().sizeFull().bg(.white).child(masked ? halo.maskFadeX(0.1, 0.1) : halo)
        }.windowOptions(WindowOptions(borderless: true)).cpuFirst(mode).srgbBlend(true).fontSmoothing(.classic)
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func cpuOnlyCosmeticBlurDegradesWithoutStartingASoftwareAdapter() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let scope = LaunchMarks.testScope()
        defer { scope.end() }
        let session = try LinuxWindowSession(app: haloApp(.only), parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        try step(session, force: true)
        let cpu = try #require(session.cpuBoot)
        #expect(!session.firstFrame && session.renderer == nil)
        #expect(!cpu.rects.isEmpty)
        #expect(cpu.phase == .waiting(tries: 0, retryAt: nil))
        #expect(LaunchMarks.marks().contains { $0.name == "cpu_first.degraded_paint" })
        #expect(!LaunchMarks.marks().contains { $0.name == "gpu.window.start" })
    }

    @Test(.enabled(if: Self.native), arguments: [CpuFirst.gpu, .only]) @MainActor
    func firstBlockedCPUFrameWarmsTheWindowGeometryBeforeHandover(mode: CpuFirst) throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let scope = LaunchMarks.testScope()
        defer { scope.end() }
        // A mask is a hard blocker even if the blur can degrade on its own.
        let session = try LinuxWindowSession(app: haloApp(mode, masked: mode == .only), parsed: ToolingArgs())
        defer { session.finish() }
        #expect(session.renderer == nil)
        session.start()
        try step(session, force: true)
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while session.cpuBoot != nil && ProcessInfo.processInfo.systemUptime < deadline {
            try step(session)
        }
        try #require(session.renderer != nil)
        #expect(!session.firstFrame)
        #expect(LaunchMarks.notes().contains { $0.name == "cpu_first.needs_gpu.element" && $0.value == "halo" })
        #expect(LaunchMarks.marks().contains { $0.name == "gpu.window.switched" })
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func cpuDrawsThenHandsTheSameNativeWindowToOpenGL() throws {
        // Each video connection owns different server-side objects, even
        // if SDL recycles the same native display address on the next open.
        for _ in 0..<3 { try exerciseHandover() }
    }

    @MainActor private func exerciseHandover() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let source = app(.only)
        let session = try LinuxWindowSession(app: source, parsed: ToolingArgs())
        defer { session.finish() }
        let id = rune_linux_id(session.window)
        #expect(session.renderer == nil)
        #expect(session.runtime.rendererKind() == .cpu)
        #expect(session.runtime.renderTier() == .softwareCpu)
        #expect(!rune_linux_make_current(session.window))
        session.start()
        try step(session, force: true)
        let cpu = try #require(session.cpuBoot)
        #expect(!session.firstFrame)
        #expect(cpu.phase == .waiting(tries: 0, retryAt: nil))
        #expect(!cpu.rects.isEmpty)
        source.handle().update { state, _ in state += 1 }
        for _ in 0..<4 { try step(session, force: true) }
        #expect(session.renderer == nil)
        cpu.startGPU(required: true)
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while session.cpuBoot != nil && ProcessInfo.processInfo.systemUptime < deadline {
            try step(session, force: true)
        }
        try #require(session.renderer != nil)
        #expect(session.cpuBoot == nil)
        #expect(cpu.phase == .gpu)
        let renderer = try #require(session.renderer)
        #expect(session.runtime.renderTier() == renderTierForAdapter(renderer.adapter.tierCandidate,
                                                                    driver: renderer.adapter.version ?? ""))
        #expect(session.runtime.rendererKind() == .gpu)
        #expect(rune_linux_id(session.window) == id)
        #expect(rune_linux_make_current(session.window))
        #expect(!rune_linux_cpu_available(session.window, 2, 2, true))
        rune_linux_set_size(session.window, 376, 244)
        for _ in 0..<3 { try step(session, force: true) }
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func automaticStartupDefersSoftwareAndReleasesPendingWorkersOnClose() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let session = try LinuxWindowSession(app: app(.auto), parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        try step(session, force: true)
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while session.renderer == nil, session.cpuBoot?.phase != .softwareDeferred,
              ProcessInfo.processInfo.systemUptime < deadline {
            try step(session, force: true)
        }
        #expect(session.renderer != nil || session.cpuBoot?.phase == .softwareDeferred)
        if let cpu = session.cpuBoot {
            #expect(session.runtime.rendererKind() == .cpu)
            #expect(session.runtime.renderTier() == .softwareCpu)
            cpu.startGPU(required: true)
            guard case .building = cpu.phase else {
                Issue.record("A deferred software adapter was not restarted on demand")
                return
            }
        }
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func preferGPUAcceptsSoftwareInsteadOfDeferring() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let session = try LinuxWindowSession(app: app(.gpu), parsed: ToolingArgs())
        defer { session.finish() }
        if session.renderer == nil { #expect(session.runtime.renderTier() == nil) }
        session.start()
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while session.renderer == nil, session.cpuBoot?.phase != .softwareDeferred,
              ProcessInfo.processInfo.systemUptime < deadline { try step(session, force: true) }
        let adapter = try #require(session.renderer?.adapter)
        #expect(session.runtime.rendererKind() == .gpu)
        #expect(session.runtime.renderTier() == renderTierForAdapter(adapter.tierCandidate, driver: adapter.version ?? ""))
        if adapter.device.lowercased().contains("llvmpipe") {
            #expect(session.runtime.renderTier() == .softwareGpu)
            if ProcessInfo.processInfo.environment["RUNE_OUTLINE_GLIDE"] == nil {
                #expect(!session.runtime.outlineGliding())
            }
        }
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func disabledModeKeepsTheExistingSDLGLRenderer() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let session = try LinuxWindowSession(app: app(.off), parsed: ToolingArgs())
        defer { session.finish() }
        #expect(session.renderer != nil)
        #expect(session.cpuBoot == nil)
        #expect(session.runtime.rendererKind() == .gpu)
        session.start()
        try step(session, force: true)
        #expect(!session.firstFrame)
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func appWarmCallbacksBorrowTheActiveWindowContext() throws {
        final class Result: @unchecked Sendable {
            let lock = NSLock()
            private var value: GpuHandle?
            var handle: GpuHandle? { lock.withLock { value } }
            func prepared(_ gpu: GpuHandle) { lock.withLock { value = gpu } }
        }
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let source = app(.off)
        let result = Result()
        do {
            let session = try LinuxWindowSession(app: source, parsed: ToolingArgs())
            defer { session.finish() }
            session.start()
            try step(session, force: true)
            let renderer = try #require(session.renderer)
            source.handle().warmGpuWith([.immediates]) { gpu in
                if gpu.withOpenGL({ $0("glBindBuffer") != nil }) == true { result.prepared(gpu) }
            }
            #expect(result.handle == nil)
            try step(session)
            let handle = try #require(result.handle)
            #expect(handle.key == renderer.compositorDeviceKey)
            #expect(handle.withOpenGL { _ in true } == nil)
            #expect(!handle.isLost)
        }
        #expect(result.handle?.isLost == true)
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func replacementKeepsNativeIdentityAndRetiresThePreviousRenderer() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        for mode: CpuFirst in [.off, .only] {
            let source = app(mode)
            let session = try LinuxWindowSession(app: source, parsed: ToolingArgs())
            defer { session.finish() }
            session.start()
            let id = rune_linux_id(session.window)
            try step(session, force: true)
            session.cpuBoot?.startGPU(required: true)
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while session.renderer == nil && ProcessInfo.processInfo.systemUptime < deadline {
                try step(session, force: true)
            }
            let old = try #require(session.renderer)
            let tracker = old.gpuTracker
            tracker.markLost(reason: "simulated device removal")
            try step(session, force: true)
            let recoveryDeadline = ProcessInfo.processInfo.systemUptime + 10
            while session.renderer == nil && !session.terminalGpuFailure &&
                    ProcessInfo.processInfo.systemUptime < recoveryDeadline {
                try step(session, force: true)
            }
            let replacement = try #require(session.renderer)
            #expect(replacement !== old)
            #expect(!replacement.gpuTracker.isLost)
            #expect(rune_linux_id(session.window) == id)
            #expect(rune_linux_make_current(session.window))
            #expect(session.runtime.rendererKind() == .gpu)
            #expect(!session.terminalGpuFailure && source.handle().windowError == nil)
            try step(session, force: true)
        }
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func terminalLossKeepsFirstReasonAndDrainsShutdownWithoutReopening() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let source = app(.only).gpuLossPolicy(.terminal)
        let session = try LinuxWindowSession(app: source, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        try step(session, force: true)
        let renderer = try #require(session.renderer)
        #expect(session.cpuBoot == nil)
        renderer.gpuTracker.markLost(reason: "terminal context loss")
        renderer.gpuTracker.markLost(reason: "later error")
        #expect(source.handle().windowError == "terminal context loss")
        try step(session, force: true)
        #expect(session.renderer == nil && session.terminalGpuFailure)
        #expect(session.handle.failure() == "terminal context loss")
        // Terminal loss keeps an already-shown window and its native close
        // control alive. Show requests cannot resurrect a hidden window.
        #expect(rune_linux_is_shown(session.window))
        session.applyHandle(.show)
        try step(session, force: true)
        #expect(session.renderer == nil && source.handle().isVisible)
        session.applyHandle(.hide)
        let hiddenDeadline = ProcessInfo.processInfo.systemUptime + 2
        while source.handle().isVisible && ProcessInfo.processInfo.systemUptime < hiddenDeadline {
            try step(session)
        }
        #expect(!rune_linux_is_shown(session.window) && !source.handle().isVisible)
        session.applyHandle(.show)
        session.applyHandle(.open)
        try step(session, force: true)
        #expect(session.renderer == nil && !source.handle().isVisible)
        #expect(!rune_linux_is_shown(session.window))
        #expect(source.handle().windowError == "terminal context loss")
        source.handle().close()
        _ = try session.turn(redraw: true)
        #expect(!session.running)
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func repeatedCloseRestoresTheRendererAndReannouncesTheWindow() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        for mode in [CpuFirst.off, .only] {
            var announcements = 0
            var releases = 0
            let app = App(title: "Release graphics", size: Vec2(210, 132), state: 0) { number, _ in
                text("Window \(number)").key("status").sizeFull()
            }
            .cpuFirst(mode).srgbBlend(true).fontSmoothing(.classic)
            .keepRunning().releaseGpuWhenClosed()
            .onWindow { _ in announcements += 1 }
            .onWindowReleased { _ in releases += 1 }
            let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
            defer { session.finish() }
            let id = rune_linux_id(session.window)
            session.start()
            try step(session, force: true)
            try #require(session.runtime.textSystem.cachedLayoutCount > 0)
            for index in 1...4 {
                let old = session.renderer
                if index.isMultiple(of: 2) { session.applyHandle(.hide) }
                else { session.applyHandle(.close) }
                #expect(session.running && !session.terminalGpuFailure)
                #expect(!session.runtime.liveVisible)
                #expect(session.renderer == nil && session.cpuBoot == nil)
                #expect(!rune_linux_make_current(session.window))
                #expect(session.runtime.textSystem.cachedLayoutCount == 0)
                #expect(releases == index && announcements == index)
                app.handle().update { state, _ in state += 1 }
                app.handle().show()
                let deadline = ProcessInfo.processInfo.systemUptime + 5
                while (session.runtime.textSystem.cachedLayoutCount == 0 || !session.runtime.liveVisible)
                    && ProcessInfo.processInfo.systemUptime < deadline {
                    try step(session, force: true)
                }
                #expect(announcements == index + 1)
                #expect(session.runtime.state == index)
                #expect(session.runtime.element(byKey: "status")?.text == "Window \(index)")
                #expect(rune_linux_id(session.window) == id)
                if mode == .off {
                    let new = try #require(session.renderer)
                    #expect(old !== new)
                    #expect(rune_linux_make_current(session.window))
                } else {
                    #expect(session.cpuBoot != nil && session.renderer == nil)
                }
            }
            session.finish()
            #expect(announcements == 5 && releases == 5)
        }
    }

    @Test(.enabled(if: Self.native)) @MainActor
    func hideDuringCpuHandoverCannotInstallTheRetiredWorker() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let source = app(.only).keepRunning().releaseGpuWhenClosed()
        let session = try LinuxWindowSession(app: source, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        try step(session, force: true)
        let old = try #require(session.cpuBoot)
        old.startGPU(required: true)
        session.applyHandle(.hide)
        #expect(session.cpuBoot == nil && session.renderer == nil)
        source.handle().show()
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while session.cpuBoot == nil && ProcessInfo.processInfo.systemUptime < deadline {
            try step(session, force: true)
        }
        let resumed = try #require(session.cpuBoot)
        #expect(resumed !== old)
        resumed.startGPU(required: true)
        while session.renderer == nil && ProcessInfo.processInfo.systemUptime < deadline {
            try step(session, force: true)
        }
        #expect(session.renderer != nil && !session.terminalGpuFailure)
        #expect(session.runtime.rendererKind() == .gpu)
    }
}
#endif
