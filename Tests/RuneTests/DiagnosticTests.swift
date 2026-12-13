import Foundation
import Testing
@testable import Rune

private final class DiagnosticLog: @unchecked Sendable {
    private let lock = NSLock()
    private let thread = ObjectIdentifier(Thread.current)
    private var received: [Diagnostic] = []

    var entries: [Diagnostic] { lock.withLock { received } }

    func record(_ item: Diagnostic, anyThread: Bool = false) {
        if anyThread || ObjectIdentifier(Thread.current) == thread {
            lock.withLock { received.append(item) }
        }
    }

    func subscribe() -> DiagnosticGuard {
        tapDiagnostics { [self] in record($0) }
    }
}

@Suite("Independent structured diagnostic listeners", .serialized)
struct DiagnosticTests {
    @Test func embeddedUsageFailureRestoresTheAcceptedModeAndReportsBothPhases() throws {
        let log = DiagnosticLog()
        let token = log.subscribe()
        defer { token.cancel() }
        var usage = MetalCopySrc.framebufferOnly
        usage.step(.preAcquire(needed: true))
        let initial = usage.verifyEmbeddedUsage(framebufferOnly: true, upgrade: false)
        #expect(usage == .framebufferOnly)
        #expect(initial == .surface("embedded layer surface refused COPY_SRC reconfiguration"))
        usage.step(.postStep(needed: true))
        let upgrade = usage.verifyEmbeddedUsage(framebufferOnly: true, upgrade: true)
        #expect(usage == .framebufferOnly)
        #expect(upgrade == .surface("embedded layer surface refused COPY_SRC upgrade"))
        usage.step(.preAcquire(needed: true))
        let accepted = usage.verifyEmbeddedUsage(framebufferOnly: false, upgrade: false)
        #expect(accepted == nil)
        #expect(usage == .active)
        let reports = log.entries.filter { $0.code == .surfaceFeatureFallback }
        #expect(reports.count == 2)
        #expect(reports.allSatisfy { $0.severity == .degraded && $0.subsystem == .surface })
    }

    @Test func stableNamesAndTrimmingAcrossMultibyteScalarBoundaries() {
        #expect(DiagnosticSeverity.allCases.map(\.rawValue) == ["degraded", "error", "fatal"])
        #expect(DiagnosticSubsystem.allCases.map(\.rawValue) == ["gpu", "surface", "shader", "overlay", "image"])
        let names = DiagnosticCode.allCases.map(\.rawValue)
        #expect(Set(names).count == 35)
        #expect(DiagnosticCode.displayLinkWatchdogTripped.subsystem == .surface)
        #expect(DiagnosticSeverity.allCases.map(\.description) == DiagnosticSeverity.allCases.map(\.rawValue))
        #expect(DiagnosticSubsystem.allCases.map(\.description) == DiagnosticSubsystem.allCases.map(\.rawValue))
        #expect(DiagnosticCode.allCases.map(\.description) == names)
        for code in DiagnosticCode.allCases {
            if code == .diagnosticsMuted {
                #expect(code.subsystem == nil)
            } else if code == .displayLinkWatchdogTripped {
                #expect(code.subsystem == .surface)
            } else {
                #expect(code.subsystem?.rawValue == code.rawValue.split(separator: "_").first.map(String.init))
            }
        }
        #expect(names.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0 == "_" || $0.isLowercase } })
        #expect(Diagnostic.truncateMessage(" \n\t ", fallback: "  empty  ") == "empty")
        let exact = String(repeating: "a", count: MAX_DIAGNOSTIC_MESSAGE_BYTES)
        #expect(Diagnostic.truncateMessage(" \(exact) ", fallback: "") == exact)
        #expect(Diagnostic.truncateMessage(exact + "b", fallback: "") == String(exact.dropLast(3)) + "...")
        let prefix = String(exact.dropLast(5))
        #expect(Diagnostic.truncateMessage(prefix + "🦀🦀", fallback: "") == prefix + "...")
    }

    @Test func primaryReplacementAndScopedTapsHaveIndependentLifetimes() {
        defer { clearDiagnosticHook() }
        let first = DiagnosticLog(), second = DiagnosticLog()
        let a = DiagnosticLog(), b = DiagnosticLog(), c = DiagnosticLog()
        onDiagnostic { first.record($0) }
        let ga = a.subscribe()
        let gb = b.subscribe()
        Diagnostic.emit(.gpu, .error, .gpuNoAdapter, message: "a")
        onDiagnostic { second.record($0) }
        let gc = c.subscribe()
        Diagnostic.emit(.gpu, .error, .gpuNoAdapter, message: "a")
        gb.cancel()
        gb.cancel()
        Diagnostic.emit(.gpu, .error, .gpuNoAdapter, message: "b")
        clearDiagnosticHook()
        ga.cancel()
        Diagnostic.emit(.gpu, .error, .gpuNoAdapter, message: "c")
        gc.cancel()
        #expect(first.entries.map(\.message) == ["a"])
        #expect(second.entries.map(\.message) == ["a", "b"])
        #expect(a.entries.map(\.message) == ["a", "b"])
        #expect(b.entries.map(\.message) == ["a"])
        #expect(c.entries.map(\.message) == ["a", "b", "c"])
    }

    @Test func hooksCanReplaceThemselvesAndThrowWithoutBlockingTheirSiblings() {
        struct Stopped: Error {}
        defer { clearDiagnosticHook() }
        let replacement = DiagnosticLog(), tap = DiagnosticLog()
        let guardToken = tap.subscribe()
        onDiagnostic { _ in
            Diagnostic.emit(.gpu, .fatal, .gpuBackendUnavailable, message: "recursive")
            onDiagnostic { replacement.record($0) }
            throw Stopped()
        }
        Diagnostic.emit(.surface, .error, .gpuBackendFeatureFallback, message: "first")
        Diagnostic.emit(.surface, .error, .gpuBackendFeatureFallback, message: "second")
        guardToken.cancel()
        #expect(tap.entries.map(\.message) == ["first", "second"])
        #expect(replacement.entries.map(\.message) == ["second"])
    }

    @Test func boundedDeduplicationIncludesWindowAndPreservesEventTiming() throws {
        let log = DiagnosticLog()
        let guardToken = log.subscribe()
        let before = ProcessInfo.processInfo.systemUptime
        for window in ["  primary ", "primary", " popup "] {
            Diagnostic.emit(.surface, .error, .gpuSurfaceReplaceRetry, window: window, message: " trim ")
        }
        for index in 2..<(MAX_DISTINCT_PER_CODE + 8) {
            Diagnostic.emit(.surface, .error, .gpuSurfaceReplaceRetry, message: "failure \(index)")
        }
        Diagnostic.emit(.image, .degraded, .gpuNoAdapter, window: "\n", message: "")
        guardToken.cancel()
        let entries = log.entries
        #expect(entries.count == MAX_DISTINCT_PER_CODE + 2)
        #expect(entries.prefix(2).compactMap(\.window) == ["primary", "popup"])
        #expect(entries.first?.message == "trim")
        let muted = try #require(entries.dropFirst(MAX_DISTINCT_PER_CODE).first)
        #expect(muted.code == .diagnosticsMuted && muted.severity == .degraded)
        #expect(muted.message.contains("distinct") && muted.window == nil)
        #expect(entries.last?.message == "gpu_no_adapter" && entries.last?.window == nil)
        #expect(entries.allSatisfy { before <= $0.at && $0.at <= ProcessInfo.processInfo.systemUptime })
    }

    @Test func windowRecoveryUnmutesOnlyTheRecoveredWindow() {
        let log = DiagnosticLog()
        let token = log.subscribe()
        func report(window: String?, _ message: String) {
            Diagnostic.emit(.surface, .error, .surfaceConfigureFailed, window: window, message: message)
        }
        report(window: " host ", "timeout")
        report(window: "popup", "timeout")
        for i in 2...MAX_DISTINCT_PER_CODE { report(window: nil, "error \(i)") }
        #expect(log.entries.last?.code == .diagnosticsMuted)
        Diagnostic.resetCodeForWindow(.surfaceConfigureFailed, window: "unrelated")
        report(window: "other", "new")
        #expect(log.entries.last?.code == .diagnosticsMuted)
        Diagnostic.resetCodeForWindow(.surfaceConfigureFailed, window: "  host\n")
        report(window: "popup", "timeout")
        report(window: "host", "timeout")
        #expect(log.entries.count == MAX_DISTINCT_PER_CODE + 2)
        #expect(log.entries.last?.window == "host")
        Diagnostic.resetCodeForWindow(.surfaceConfigureFailed, window: " ")
        report(window: nil, "error 2")
        #expect(log.entries.last?.message == "error 2")
        token.cancel()
    }

    @Test func listenersAndResetsAdvanceTheDiagnosticGeneration() {
        defer { clearDiagnosticHook() }
        let log = DiagnosticLog()
        let a = log.subscribe()
        let e1 = Diagnostic.listenerEpoch
        let b = log.subscribe()
        let e2 = Diagnostic.listenerEpoch
        onDiagnostic { _ in }
        let e3 = Diagnostic.listenerEpoch
        Diagnostic.resetCode(.shaderLayerInlineFallback)
        let e4 = Diagnostic.listenerEpoch
        Diagnostic.resetCodeForWindow(.gpuDeviceLost, window: "popup")
        let e5 = Diagnostic.listenerEpoch
        #expect(e1 > 0 && e2 > e1 && e3 > e2 && e4 > e3 && e5 > e4)
        b.cancel()
        a.cancel()
    }

    @Test func destroyingAReplacedHookCanReenterTheRegistry() {
        final class Owner: @unchecked Sendable {
            deinit { clearDiagnosticHook() }
        }
        weak var released: Owner?
        do {
            let owner = Owner()
            released = owner
            onDiagnostic { [owner] _ in withExtendedLifetime(owner) {} }
        }
        #expect(released != nil)
        onDiagnostic { _ in }
        #expect(released == nil)
        clearDiagnosticHook()
    }

    #if !os(WASI)
    @Test func backgroundEmissionRunsOnThePostingThread() {
        let log = DiagnosticLog()
        let token = tapDiagnostics { item in
            if item.message == "worker" { log.record(item, anyThread: true) }
        }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            Diagnostic.emit(.surface, .fatal, .gpuBackendOsUnsupported, message: "worker")
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 5) == .success)
        token.cancel()
        #expect(log.entries.count == 1)
    }
    #endif

    @Test func discreteLossRepeatsAndResetsWithoutDisturbingOtherCodes() {
        let log = DiagnosticLog()
        let token = log.subscribe()
        Diagnostic.emit(.gpu, .error, .gpuAdapterFallback, message: "one")
        for _ in 0...MAX_DISTINCT_PER_CODE {
            GpuDeviceTracker.reportDeviceLost("DXGI_ERROR_DEVICE_REMOVED")
        }
        Diagnostic.resetCode(.gpuDeviceLost)
        GpuDeviceTracker.reportDeviceLost("DXGI_ERROR_DEVICE_REMOVED")
        Diagnostic.emit(.gpu, .error, .gpuAdapterFallback, message: "one")
        token.cancel()
        let seen = log.entries
        #expect(seen.filter { $0.code == .gpuAdapterFallback }.count == 1)
        #expect(seen.filter { $0.code == .gpuDeviceLost }.count == MAX_DISTINCT_PER_CODE + 1)
        #expect(seen.dropLast().last?.code == .diagnosticsMuted)
        #expect(seen.last?.message.contains("DXGI_ERROR_DEVICE_REMOVED") == true)
    }

    @Test func freshTapsObserveOlderDriverTextEvenWhenStderrIsMuted() {
        let gpu = GpuDeviceTracker()
        #expect(gpu.recordUncapturedError(message: "early"))
        let a = DiagnosticLog()
        let token = a.subscribe()
        #expect(!gpu.recordUncapturedError(message: "early"))
        #expect(a.entries.count == 1)
        for i in 0..<GpuLossConstants.printedLimit { _ = gpu.recordUncapturedError(message: "other \(i)") }
        #expect(gpu.isMuted)
        let b = DiagnosticLog()
        let late = b.subscribe()
        #expect(!gpu.recordUncapturedError(message: "tail"))
        late.cancel()
        token.cancel()
        #expect(b.entries.map(\.code) == [.gpuUncapturedError])
        #expect(b.entries.first?.message == "a GPU error went uncaptured: tail")
    }

    @Test func everyBackendFallbackDistinguishesItsCause() {
        let log = DiagnosticLog()
        let token = log.subscribe()
        GpuBackendPolicy.reportMetalFeatureMissing()
        GpuBackendPolicy.reportMetalUnavailable("no MTLSharedEvent")
        GpuBackendPolicy.reportMetalOSUnsupported()
        GpuBackendPolicy.reportMetalFeatureFallback("POLYGON_MODE_LINE")
        token.cancel()
        #expect(log.entries.map(\.code) == [
            .gpuBackendFeatureMissing, .gpuBackendUnavailable, .gpuBackendOsUnsupported, .gpuBackendFeatureFallback
        ])
        #expect(log.entries.allSatisfy { $0.subsystem == .gpu && $0.severity == .degraded && $0.window == nil })
        let expected = ["metal-backend", "no MTLSharedEvent", "macOS 13", "POLYGON_MODE_LINE"]
        for (entry, text) in zip(log.entries, expected) { #expect(entry.message.contains(text)) }
    }

    @Test func aQuietAdapterRequestDefersTheHookUntilAfterTheCallerReleasesItsLock() {
        let log = DiagnosticLog()
        let token = log.subscribe()
        let quiet = GpuAdapterPicker.pickQuiet(candidates: [], presented: true, env: [:], appPower: nil)
        let sw = GpuAdapterPicker.pickSoftwareQuiet(candidates: [], presented: true)
        #expect(log.entries.isEmpty)
        if case .failure(let error) = quiet {
            GpuPickLogger.shared.logFailure(error.description, sink: { _ in })
        } else { Issue.record("Expected a missing GPU") }
        #expect(log.entries.count == 1)
        _ = GpuAdapterPicker.pick(candidates: [], presented: true,
                                  env: ["WGPU_ADAPTER_NAME": "missing"], appPower: nil)
        _ = GpuAdapterPicker.pickSoftware(candidates: [], presented: true)
        token.cancel()
        if case .success = sw { Issue.record("Expected a missing software adapter") }
        #expect(log.entries.count == 3)
        #expect(log.entries.allSatisfy { $0.subsystem == .gpu && $0.severity == .error &&
            $0.code == .gpuNoAdapter && $0.message.hasPrefix("no GPU: ") })
    }

    @Test func recoveryWarningsCarryTheWindowThroughRetrySoftwareAndExhaustion() {
        struct Removed: Error, CustomStringConvertible { let description = "DXGI_ERROR_DEVICE_REMOVED" }
        let log = DiagnosticLog()
        let token = log.subscribe()
        var restart = WindowDeviceRecovery()
        for t in 0...8 {
            _ = restart.step(at: Double(t), policy: .automatic, software: true, window: "inspector") { _ in
                throw Removed()
            }
        }
        token.cancel()
        let entries = log.entries
        #expect(entries.map(\.code) == [.gpuSurfaceReplaceRetry, .gpuSoftwareFallback, .gpuSurfaceGiveUp])
        #expect(entries.map(\.severity) == [.error, .degraded, .fatal])
        #expect(entries.allSatisfy { $0.window == "inspector" && $0.subsystem == .gpu })
        #expect(entries.first?.message.contains("DXGI_ERROR_DEVICE_REMOVED") == true)
        #expect(entries.last?.message == restart.failure)
    }

    @Test func installingAHealthyDeviceRearmsTheLossBudgetAndALostDeviceDoesNot() {
        let log = DiagnosticLog()
        let token = log.subscribe()
        for _ in 0...MAX_DISTINCT_PER_CODE { GpuDeviceTracker.reportDeviceLost("device removed") }
        let host = WindowGpuLoss(policy: .recover)
        let shared: AppShared<Void>? = nil
        let lost = GpuDeviceTracker()
        lost.markLost(reason: "already lost")
        let handle = WindowHandle(key: "preview")
        host.attach(to: lost, shared: shared, handle: handle, waker: Waker())
        GpuDeviceTracker.reportDeviceLost("device removed")
        #expect(log.entries.last?.code == .diagnosticsMuted)
        host.attach(to: GpuDeviceTracker(), shared: shared, handle: handle, waker: Waker())
        GpuDeviceTracker.reportDeviceLost("device removed")
        token.cancel()
        #expect(log.entries.filter { $0.code == .gpuDeviceLost }.count == MAX_DISTINCT_PER_CODE + 1)
        #expect(log.entries.last?.code == .gpuDeviceLost)
    }
}


extension DiagnosticTests {
    @Test func eachForegroundWatchdogTripProducesDistinctWindowDiagnostic() throws {
        let log = DiagnosticLog()
        let listener = log.subscribe()
        defer { withExtendedLifetime(listener) {} }
        var pacer = IOSPacer()
        let now = IOSInstant(seconds: 1)
        _ = pacer.stepPure(.resume(now: now))
        _ = pacer.stepPure(.nativeTick)
        for i in 1...2 {
            _ = pacer.stepWithWindow(.foreground(now: now + .seconds(i)), window: "preview")
            guard case let .watching(attempt, due) = pacer.state else {
                Issue.record("No foreground watchdog")
                return
            }
            _ = pacer.stepWithWindow(.timerFired(attempt: attempt, now: due), window: "preview")
        }
        let entries = log.entries.filter { $0.code == .displayLinkWatchdogTripped && $0.window == "preview" }
        try #require(entries.count == 2)
        #expect(entries.allSatisfy { $0.subsystem == .surface && $0.severity == .degraded })
        #expect(entries[0].message.contains("trip=1"))
        #expect(entries[1].message.contains("trip=2"))
    }
}
