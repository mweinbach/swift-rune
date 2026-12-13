// crates/rune/src/window/event_loop.rs

#if os(macOS) || os(Linux) || os(Windows)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(WinSDK)
import WinSDK
#endif

/// When a standalone application has waited out its GPU shutdown budget,
/// running driver destructors alongside a worker still creating a device is unsafe.
enum DesktopLoopExit: Equatable {
    case drained
    case endProcess(code: Int32, message: String)

    static func action(_ outcome: WarmMachine.ShutdownOutcome,
                       result: Result<Void, any Error>,
                       pixelCheckFailed: Bool = false) -> DesktopLoopExit {
        guard case let .timedOut(remaining) = outcome else { return .drained }
        let seconds = Int(WarmMachine.shutdownTimeoutSeconds)
        let note = "rune: \(remaining) GPU warm-up thread(s) did not finish within \(seconds) s before exit" +
            "; ending process without destructors"
        switch result {
        case .success: return .endProcess(code: pixelCheckFailed ? 3 : 0, message: note)
        case .failure(let error) where error is ToolingCheckFailed:
            return .endProcess(code: 3, message: note)
        case .failure(let error):
            return .endProcess(code: 1, message: "rune: \(error)\n\(note)")
        }
    }

    func apply() {
        guard case let .endProcess(code, message) = self else { return }
        RuneStandardIO.error(message + "\n")
        #if os(Windows)
        TerminateProcess(GetCurrentProcess(), UInt32(code))
        ExitProcess(UInt32(code))
        #else
        _exit(code)
        #endif
    }
}

/// Scoped to the application entry point. The throwing host API and a
/// stand-alone shutdownGpu() call always leave process ownership with the caller.
@MainActor
private final class StandaloneWindowRun {
    static var current: StandaloneWindowRun?
    var outcome: WarmMachine.ShutdownOutcome?

    func finish(_ result: Result<Void, any Error>) {
        let failed = loopPixelCheckFailed()
        if let outcome {
            DesktopLoopExit.action(outcome, result: result, pixelCheckFailed: failed).apply()
        }
        if failed {
            // The renderer has already reported the mismatch. A clean
            // shutdown still needs the check runner's nonzero exit status.
            RuneStartup.handleResult(.failure(ToolingCheckFailed("loop pixel check failed")))
        }
    }
}

extension RuneStartup {
    /// AppKit may finish inside applicationWillTerminate without unwinding run().
    @MainActor static func shutdownWindowGPU(terminating: Bool = false) {
        guard let run = StandaloneWindowRun.current else {
            _ = shutdownGpu()
            return
        }
        if run.outcome == nil { run.outcome = shutdownGpuOutcome() }
        if terminating { run.finish(.success(())) }
    }
}
#endif

extension RuneStartup {
    @MainActor static func startApplication(_ body: () throws -> Void) {
        #if os(macOS) || os(Linux) || os(Windows)
        let run = StandaloneWindowRun()
        let previous = StandaloneWindowRun.current
        StandaloneWindowRun.current = run
        defer { StandaloneWindowRun.current = previous }
        let result = Result { try body() }
        run.finish(result)
        handleResult(result)
        #else
        started(body)
        #endif
    }
}
