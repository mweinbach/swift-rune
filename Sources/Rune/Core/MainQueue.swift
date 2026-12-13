#if canImport(Dispatch) && !os(WASI)
import Dispatch
#endif

/// Saturate before multiplying the seconds component, including when
/// Duration carries a subsecond remainder at the signed nanosecond limit.
func dispatchDeltaNS(_ delay: Duration) -> Int64 {
    guard delay > .zero else { return 0 }
    let parts = delay.components
    let (base, secondsOverflow) = parts.seconds.multipliedReportingOverflow(by: 1_000_000_000)
    guard !secondsOverflow else { return .max }
    let (ns, fractionOverflow) = base.addingReportingOverflow(parts.attoseconds / 1_000_000_000)
    return fractionOverflow ? .max : ns
}

/// Dispatch a main-queue job once. Throwing out of a job must not unwind
/// through the platform event loop.
public func onMain(_ job: @escaping @Sendable () throws -> Void) {
    onMainAfter(.zero, job)
}

/// Dispatch once after a relative delay. The zero-delay path remains async.
public func onMainAfter(_ delay: Duration, _ job: @escaping @Sendable () throws -> Void) {
    let ns = dispatchDeltaNS(delay)
    let run: @Sendable () -> Void = {
        do { try job() }
        catch { print("rune: main queue job threw \(error)") }
    }
    #if os(WASI)
    WASIEventLoop.schedule(after: Double(ns) / 1_000_000_000, run)
    #elseif canImport(Dispatch)
    if ns == 0 {
        DispatchQueue.main.async(execute: run)
    } else {
        let (target, overflow) = DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(UInt64(ns))
        let deadline = overflow ? DispatchTime.distantFuture : DispatchTime(uptimeNanoseconds: target)
        DispatchQueue.main.asyncAfter(deadline: deadline, execute: run)
    }
    #else
    Task { @MainActor in
        if ns > 0 { try? await Task.sleep(nanoseconds: UInt64(ns)) }
        run()
    }
    #endif
}
