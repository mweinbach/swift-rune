import Foundation

// MARK: - Opt-in per-window panic recovery (`runtime/panic_recovery.rs`, upstream ad82aeff9)
//
// When a window opts in via `Runtime.recoverPanics(_:)`, `Runtime.recoverPanicsWith(_:)`, or
// `Runtime.onPanic(_:)` (the `App::recover_panics` / `App::recover_panics_with` /
// `App::on_panic` options, forwarded by `PanicRecoveryConfig`), a *recoverable panic* raised inside
// that window's view, virtual row builders, memo closures, `poll`, event handlers, or update
// callbacks discards the failed view build or handler transaction and renders a fallback UI until
// `Tx.recoverPanic()` or `Runtime.recoverPanic()` clears it. A second panic within
// `PanicRecovery.repeatWindowSecs` of reloading keeps the fallback latched and marks
// `PanicReport.isRepeat` so a persistently broken view cannot loop.
//
// ## How Swift failures map onto upstream's `catch_unwind`
//
// Rust unwinds a `panic!` and Rune catches it with `std::panic::catch_unwind`. Swift has no
// unwinding: a trap (`fatalError`, `precondition`, force-unwrapping `nil`, array index out of
// range, integer overflow, …) terminates the process and **cannot be caught or recovered** —
// it behaves like upstream under `panic = "abort"`, where this setting is a safe no-op.
//
// Only these Swift failure paths are recoverable, and they map onto upstream's phases exactly:
//
// | Swift failure path | Recovered as |
// |---|---|
// | `runePanic(_:)` / `runePanicAny(_:)` / `cx.reportPanic(_:)` inside `view`, a memo closure, a virtual row builder, or a custom fallback | `PanicPhase.view` |
// | `runePanic(_:)` or `tx.reportPanic(_:)` inside `poll` | `PanicPhase.poll` |
// | `tx.reportPanic(_:)` / `tx.catchingPanic { try … }` inside any element or window handler | `PanicPhase.handler` |
// | `runePanic(_:)`, `tx.reportPanic(_:)`, or a Swift `throw` from `Runtime.tryUpdate` / `tryUpdateIf` | `PanicPhase.update` |
// | `Runtime.reportPanic(_:message:)` from host or app code (e.g. a caught error elsewhere) | the phase passed |
//
// Because the Swift closure keeps running after `runePanic` returns (there is nothing to
// unwind), code that raises a recoverable panic should return right after it (any value — the
// build or transaction it belongs to is discarded). With recovery **disabled**, `runePanic` and a
// panicking `Tx` trap with `fatalError`, matching upstream where a panic unwinds out of the
// runtime by default.

/// Which part of a window's turn panicked when opt-in panic recovery caught it (`PanicPhase`).
public enum PanicPhase: String, Sendable, Hashable, CaseIterable, CustomStringConvertible {
    /// Inside the app's `view` function, a memo closure, or a virtual row builder.
    case view
    /// Inside the app's `poll`.
    case poll
    /// Inside an element or window input/lifecycle handler (`onClick`, `onKey`, `onDrag`,
    /// `onMount`, `onFocus`, `onVisibility`, `onModifiers`, `onIme`, etc.).
    case handler
    /// Inside `Runtime.update` / `updateIf` or a window lifecycle callback.
    case update

    /// Short lowercase label for logs and `PanicReport.details` (`PanicPhase::as_str`).
    public var asStr: String { rawValue }

    public var description: String { rawValue }
}

/// Details of a panic caught in a window with opt-in panic recovery enabled (`PanicReport`).
public struct PanicReport: Sendable, Equatable, CustomStringConvertible {
    /// Which phase of the window's turn panicked.
    public let phase: PanicPhase
    /// Message carried by the panic payload (a `String`, an `Error`'s description, or
    /// `"<non-string panic>"` for other payloads).
    public let message: String
    /// Number of panics caught in this recovery episode (1 on the first panic, incrementing on
    /// rapid repeat panics within the repeat window).
    public let count: UInt32
    /// `true` when a second panic happened soon after reloading, indicating a persistent error
    /// where the fallback should stay visible instead of auto-retrying.
    public let isRepeat: Bool
    /// Runtime clock (seconds) when the panic was caught.
    public let clock: Double

    internal init(phase: PanicPhase, message: String, count: UInt32, isRepeat: Bool, clock: Double) {
        self.phase = phase
        self.message = message
        self.count = count
        self.isRepeat = isRepeat
        self.clock = clock
    }

    /// Human-readable one-line summary suitable for display or copying to the clipboard.
    public var details: String {
        count > 1 ? "[\(phase)] \(message) (repeated \(count)x)" : "[\(phase)] \(message)"
    }

    public var description: String { details }
}

/// Extracts a readable message from a panic payload (`panic_message`): strings verbatim, Swift
/// `Error`s via `String(describing:)`, and `"<non-string panic>"` for anything else.
internal func panicMessage(_ payload: Any) -> String {
    switch payload {
    case let s as String: return s
    case let s as Substring: return String(s)
    case let s as StaticString: return s.description
    case let error as any Error: return String(describing: error)
    default: return "<non-string panic>"
    }
}

/// Namespace for the per-window panic recovery state machine (`panic_recovery.rs`).
public enum PanicRecovery {
    /// Window (in runtime clock seconds) after a recovery attempt during which a second panic is
    /// flagged as a rapid repeat (`PanicReport.isRepeat`) so the fallback stays latched instead of
    /// looping (`REPEAT_WINDOW_SECS`).
    public static let repeatWindowSecs: Double = 5.0

    /// Explicit per-window recovery state machine (`RecoveryState`).
    internal enum State: Equatable, Sendable {
        /// Normal rendering with no recent panic.
        case healthy
        /// A panic was caught and this window is rendering its fallback UI until recovered.
        case panicked(report: PanicReport)
        /// Recovery was requested at `recoveredAt` after `priorCount` panics; a second panic before
        /// `recoveredAt + repeatWindowSecs` marks `PanicReport.isRepeat`.
        case recovering(recoveredAt: Double, priorCount: UInt32)
    }

    /// Events driving `step` (`RecoveryEvent`).
    internal enum Event: Equatable, Sendable {
        case panicked(phase: PanicPhase, message: String, now: Double)
        case recover(now: Double)
        case healthyBuild(now: Double)
    }

    /// Effects returned by `step` (`RecoveryEffect`).
    internal enum Effect: Equatable, Sendable {
        /// Notify the app's `onPanic` hook (if registered).
        case notifyApp
        /// Clear the memo cache and mark the window dirty so the next commit rebuilds.
        case rebuild
    }

    /// Pure transition function for per-window panic recovery (`step`).
    internal static func step(_ state: inout State, _ event: Event) -> [Effect] {
        switch (state, event) {
        case let (.healthy, .panicked(phase, message, now)):
            state = .panicked(report: PanicReport(phase: phase, message: message, count: 1, isRepeat: false, clock: now))
            return [.notifyApp, .rebuild]
        case let (.recovering(recoveredAt, priorCount), .panicked(phase, message, now)):
            let withinWindow = now - recoveredAt < repeatWindowSecs
            let (count, repeated): (UInt32, Bool) = withinWindow ? (priorCount.addingReportingOverflow(1).overflow ? .max : priorCount + 1, true) : (1, false)
            state = .panicked(report: PanicReport(phase: phase, message: message, count: count, isRepeat: repeated, clock: now))
            return [.notifyApp, .rebuild]
        case let (.panicked(report), .panicked(phase, message, now)):
            let count = report.count == .max ? .max : report.count + 1
            state = .panicked(report: PanicReport(phase: phase, message: message, count: count, isRepeat: true, clock: now))
            return [.notifyApp, .rebuild]
        case let (.panicked(report), .recover(now)):
            state = .recovering(recoveredAt: now, priorCount: report.count)
            return [.rebuild]
        case let (.recovering(recoveredAt, priorCount), .healthyBuild(now)):
            state = now - recoveredAt >= repeatWindowSecs
                ? .healthy
                : .recovering(recoveredAt: recoveredAt, priorCount: priorCount)
            return []
        default:
            return []
        }
    }
}

/// Collects a recoverable panic raised while a recovery scope is bound (the Swift stand-in for
/// the unwinding payload `catch_unwind` would return). Only the first panic of a scope is kept:
/// in Rust the first panic ends the closure, so nothing after it could panic again.
internal final class PanicSink: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    func record(_ message: String) {
        lock.lock()
        if stored == nil { stored = message }
        lock.unlock()
    }

    var hasPanic: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stored != nil
    }

    func take() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let message = stored
        stored = nil
        return message
    }
}

/// The recovery scope bound while a recovering window runs app code (`catch_unwind` boundary).
internal enum PanicScope {
    @TaskLocal static var current: PanicSink? = nil
}

/// Raises a recoverable panic (the Swift counterpart of `panic!` under opt-in panic recovery).
///
/// Inside a window that opted into panic recovery — while its view, memo closures, virtual row
/// builders, custom fallback, `poll`, or `update` body runs — this records `message`; the runtime
/// then discards that build or transaction and shows the fallback UI. Return right after calling
/// it (Swift cannot unwind). Outside such a scope (recovery disabled, or no Rune turn active) it
/// traps with `fatalError`, matching upstream where a panic unwinds out of the runtime.
public func runePanic(_ message: @autoclosure () -> String, file: StaticString = #file, line: UInt = #line) {
    let text = message()
    if let sink = PanicScope.current {
        sink.record(text)
        return
    }
    fatalError(text, file: file, line: line)
}

/// `std::panic::panic_any` counterpart of `runePanic(_:)`: `String`s and `Error`s keep their text,
/// other payloads report `"<non-string panic>"`.
public func runePanicAny(_ payload: Any, file: StaticString = #file, line: UInt = #line) {
    runePanic(panicMessage(payload), file: file, line: line)
}

/// Whether a recoverable-panic scope is bound on the current turn (i.e. `runePanic` would be
/// caught instead of trapping).
public var runePanicIsRecoverable: Bool { PanicScope.current != nil }

// MARK: - Per-window configuration (`RuntimeConfig::{recover_panics, panic_fallback, on_panic}`)

/// Panic recovery options for one window, carried by `App` / `WindowSpec` into
/// `Runtime.configurePanicRecovery(_:)` (`RuntimeConfig` fields `recover_panics`,
/// `panic_fallback`, `on_panic`). Off by default.
public struct PanicRecoveryConfig<State> {
    public typealias Fallback = (State, PanicReport, inout Cx<State>) -> El<State>
    public typealias Hook = (inout State, PanicReport, inout Tx) -> Void

    /// Whether panics in this window are caught (`recover_panics`).
    public var recoverPanics: Bool = false
    /// Custom fallback view rendered while panicked (`panic_fallback`).
    public var panicFallback: Fallback? = nil
    /// Callback invoked whenever a panic is caught (`on_panic`).
    public var onPanic: Hook? = nil

    public init() {}

    /// `App::recover_panics`: opts this window into catching recoverable panics.
    public func recoverPanics(_ enabled: Bool) -> Self {
        var copy = self
        copy.recoverPanics = enabled
        return copy
    }

    /// `App::recover_panics_with`: enables recovery with a custom fallback view.
    public func recoverPanicsWith(_ fallback: @escaping Fallback) -> Self {
        var copy = self
        copy.recoverPanics = true
        copy.panicFallback = fallback
        return copy
    }

    /// `App::on_panic`: registers a callback for caught panics, enabling recovery.
    public func onPanic(_ hook: @escaping Hook) -> Self {
        var copy = self
        copy.recoverPanics = true
        copy.onPanic = hook
        return copy
    }
}

/// Per-window panic recovery state owned by a `Runtime` (`PanicRecovery` in `CommitState`).
internal final class PanicRecoveryStore<S> {
    var enabled = false
    var state: PanicRecovery.State = .healthy
    var pendingNotify: PanicReport?
    var inHook = false
    var caughtInFrame = false
    var fallback: PanicRecoveryConfig<S>.Fallback?
    var onPanic: PanicRecoveryConfig<S>.Hook?
    let sink = PanicSink()

    var isPanicked: Bool {
        if case .panicked = state { return true }
        return false
    }

    var report: PanicReport? {
        if case let .panicked(report) = state { return report }
        return nil
    }

    /// The sink to bind for app code: only a recovering window catches.
    var scopeSink: PanicSink? { enabled ? sink : nil }
}

private let txPanicMessageKey = "rune.panicRecovery.message"
private let txPanicDiscardKey = "rune.panicRecovery.discard"
private let txRecoverPanicKey = "rune.panicRecovery.recover"

// MARK: - Tx API (`el/tx/window.rs`, `el/tx/cold.rs`)

public extension Tx {
    /// Clears this window's panicked state after panic recovery caught a panic, so the next
    /// commit rebuilds the app's normal view from a fresh memo cache (`Tx::recover_panic`).
    ///
    /// Has no effect when the window is not currently in panic recovery.
    mutating func recoverPanic() {
        runtimeActions[txRecoverPanicKey] = true
    }

    /// Whether `recoverPanic()` was requested on this transaction.
    var recoverPanicRequested: Bool { runtimeActions[txRecoverPanicKey] != nil }

    /// Marks this handler (or `poll` / `update` body) as panicked with `message`: the whole
    /// transaction is dropped and the window shows its panic fallback — the Swift counterpart
    /// of a `panic!` inside a handler caught by upstream's `run_guarded_handler`. Only the first
    /// report on a transaction is kept. Without panic recovery enabled the runtime traps with
    /// `fatalError` when it applies this transaction, as an uncaught panic would.
    mutating func reportPanic(_ message: String) {
        if runtimeActions[txPanicMessageKey] == nil {
            runtimeActions[txPanicMessageKey] = message
        }
    }

    /// Runs `body`; a thrown Swift error becomes `reportPanic(String(describing: error))` and
    /// `nil` is returned. Lets throwing code inside a non-throwing handler participate in panic
    /// recovery.
    @discardableResult
    mutating func catchingPanic<T>(_ body: () throws -> T) -> T? {
        do {
            return try body()
        } catch {
            reportPanic(panicMessage(error))
            return nil
        }
    }

    /// The panic message reported on this transaction, if any.
    var reportedPanic: String? { runtimeActions[txPanicMessageKey] as? String }

    /// Drops this transaction silently (used by throwing update bridges when recovery is off and
    /// the error is rethrown to the caller instead).
    internal mutating func discardForPanic() {
        runtimeActions[txPanicDiscardKey] = true
    }

    internal var carriesPanicSignal: Bool {
        !runtimeActions.isEmpty
            && (runtimeActions[txPanicMessageKey] != nil || runtimeActions[txRecoverPanicKey] != nil
                || runtimeActions[txPanicDiscardKey] != nil)
    }
}

public extension Cx {
    /// Raises a recoverable panic from a view (`PanicPhase.view`); see `runePanic(_:)`.
    func reportPanic(_ message: String, file: StaticString = #file, line: UInt = #line) {
        runePanic(message, file: file, line: line)
    }
}

// MARK: - Runtime API (`runtime/api/frame.rs`, `runtime/api/update.rs`, `app/hooks.rs`)

extension Runtime {
    /// Opts this window into catching recoverable panics inside its view, virtual row builders,
    /// `poll`, event handlers, and update callbacks (off by default; `App::recover_panics`).
    ///
    /// A caught panic discards the failed view build or handler transaction, keeps other windows
    /// running, and shows Rune's built-in fallback UI (a "Something went wrong in this window"
    /// card with **Reload** and **Copy details**) until `Tx.recoverPanic()` or `recoverPanic()`.
    /// Swift traps cannot be caught — see the mapping table at the top of `PanicRecovery.swift`.
    public func recoverPanics(_ enabled: Bool) {
        panicRecovery.enabled = enabled
    }

    /// Opts this window into panic recovery with a custom fallback view
    /// (`App::recover_panics_with`). If the fallback itself panics, the built-in UI is used.
    public func recoverPanicsWith(_ fallback: @escaping (State, PanicReport, inout Cx<State>) -> El<State>) {
        panicRecovery.enabled = true
        panicRecovery.fallback = fallback
    }

    /// Registers a callback invoked whenever this window catches a panic, enabling recovery
    /// (`App::on_panic`). It runs with mutable state and a fresh `Tx`; if it panics itself, its
    /// transaction is dropped and the fallback stays visible. A `tx.recoverPanic()` it asks for
    /// after a rapid repeat panic is ignored so a broken view cannot auto-retry forever.
    public func onPanic(_ hook: @escaping (inout State, PanicReport, inout Tx) -> Void) {
        panicRecovery.enabled = true
        panicRecovery.onPanic = hook
    }

    /// Applies an `App` / `WindowSpec` panic recovery configuration (`configure_runtime`).
    public func configurePanicRecovery(_ config: PanicRecoveryConfig<State>) {
        panicRecovery.enabled = config.recoverPanics
        panicRecovery.fallback = config.panicFallback
        panicRecovery.onPanic = config.onPanic
    }

    /// Whether this window catches recoverable panics.
    public var recoversPanics: Bool { panicRecovery.enabled }

    /// Whether this window is currently rendering its panic-recovery fallback UI.
    public var isPanicked: Bool { panicRecovery.isPanicked }

    /// Details of the active panic while this window renders its fallback UI (`nil` while healthy
    /// or when panic recovery is disabled; `Runtime::panic_report`).
    public var panicReport: PanicReport? { panicRecovery.report }

    /// Clears this window's panicked state so the next frame rebuilds its normal view from a
    /// fresh memo cache (same as `Tx.recoverPanic()`; `Runtime::recover_panic`).
    public func recoverPanic(at now: Double? = nil) {
        recoverPanicAt(now ?? currentTime)
    }

    /// Reports a panic caught by host or app code (the explicit Swift entry point for upstream's
    /// `handle_caught_panic`): advances the state machine, clears the memo cache, marks the window
    /// dirty, and runs `onPanic`. Returns `false` (and does nothing) when recovery is disabled, so
    /// the caller can trap or rethrow as an uncaught panic would.
    @discardableResult
    public func reportPanic(_ phase: PanicPhase, message: String, at now: Double? = nil) -> Bool {
        guard panicRecovery.enabled else { return false }
        handleCaughtPanic(phase, message: message, at: now ?? currentTime)
        return true
    }

    /// `update` whose body may `throw`: with panic recovery enabled a thrown error is caught as a
    /// `PanicPhase.update` panic (the transaction is dropped and the fallback shown); otherwise
    /// the transaction is dropped and the error rethrown (`Runtime::update` + `catch_unwind`).
    public func tryUpdate(at now: Double? = nil, _ body: (_ state: inout State, _ tx: inout Tx) throws -> Void) throws {
        var thrown: (any Error)?
        let recovering = panicRecovery.enabled
        update(at: now) { s, tx in
            do {
                try body(&s, &tx)
            } catch {
                thrown = error
                if recovering { tx.reportPanic(panicMessage(error)) } else { tx.discardForPanic() }
            }
        }
        if let thrown, !recovering { throw thrown }
    }

    /// `updateIf` whose body may `throw`; see `tryUpdate`. A caught panic reports stale (`true`).
    @discardableResult
    public func tryUpdateIf(at now: Double? = nil, _ body: (_ state: inout State, _ tx: inout Tx) throws -> Bool) throws -> Bool {
        var thrown: (any Error)?
        let recovering = panicRecovery.enabled
        let stale = updateIf(at: now) { s, tx in
            do {
                return try body(&s, &tx)
            } catch {
                thrown = error
                if recovering { tx.reportPanic(panicMessage(error)) } else { tx.discardForPanic() }
                return false
            }
        }
        if let thrown, !recovering { throw thrown }
        return stale
    }

    // MARK: Internal hooks

    /// Binds this window's recovery scope (if enabled) around app code so `runePanic` is caught.
    @inline(__always)
    internal func withPanicScope<T>(_ body: () -> T) -> T {
        let sink = panicRecovery.scopeSink
        if sink == nil && PanicScope.current == nil { return body() }
        return PanicScope.$current.withValue(sink) { body() }
    }

    /// After app code ran on `tx` inside `withPanicScope`: if it panicked (scope or
    /// `tx.reportPanic`), drops `tx`, handles the panic in `phase`, and returns `true`.
    internal func absorbPanic(_ tx: inout Tx, phase: PanicPhase, at now: Double) -> Bool {
        guard panicRecovery.enabled else { return false }
        let message = panicRecovery.sink.take() ?? tx.reportedPanic
        guard let message else { return false }
        tx = Tx()
        handleCaughtPanic(phase, message: message, at: now)
        return true
    }

    /// Called first thing by `applyTx`: a transaction carrying a reported panic is dropped and
    /// handled as a `PanicPhase.handler` panic (or traps when recovery is off); a
    /// `Tx.recoverPanic()` request recovers. Returns `true` when `tx` must not be applied.
    @inline(__always)
    internal func interceptPanicTx(_ tx: Tx, at now: Double) -> Bool {
        guard tx.carriesPanicSignal else { return false }
        if tx.runtimeActions[txPanicDiscardKey] != nil { return true }
        if let message = tx.reportedPanic {
            guard panicRecovery.enabled else {
                fatalError(message)
            }
            handleCaughtPanic(.handler, message: message, at: now)
            return true
        }
        if tx.recoverPanicRequested {
            recoverPanicAt(now)
        }
        return false
    }

    /// `recover_panic_at`.
    internal func recoverPanicAt(_ now: Double) {
        // Prevent an `onPanic` callback that unconditionally calls `tx.recoverPanic()` from
        // spinning in an automatic retry loop when a repeat panic has already happened.
        if panicRecovery.inHook, panicRecovery.report?.isRepeat == true { return }
        let effects = PanicRecovery.step(&panicRecovery.state, .recover(now: now))
        if effects.contains(.rebuild) { panicRebuild(at: now) }
    }

    /// `handle_caught_panic`: advances the state machine, clears the memo cache, marks dirty, and
    /// notifies `onPanic` inside its own recovery scope.
    internal func handleCaughtPanic(_ phase: PanicPhase, message: String, at now: Double) {
        panicRecovery.caughtInFrame = true
        let effects = PanicRecovery.step(&panicRecovery.state, .panicked(phase: phase, message: message, now: now))
        if effects.contains(.rebuild) { panicRebuild(at: now) }
        if effects.contains(.notifyApp), let report = panicRecovery.report {
            invokeOnPanic(report, at: now)
        }
    }

    /// `RecoveryEffect::Rebuild`: drop memoized subtrees (they may hold the failed build's
    /// placeholders) and the reusable resize build, then mark the window dirty.
    private func panicRebuild(at now: Double) {
        memo.invalidateAll()
        cachedResizeBuild = nil
        dirtyCommit(at: now, why: CommitWhy.dirty)
    }

    /// `invoke_on_panic`: runs the app's hook on a fresh `Tx`, dropping it if the hook panics.
    internal func invokeOnPanic(_ report: PanicReport, at now: Double) {
        guard let hook = panicRecovery.onPanic, !panicRecovery.inHook else { return }
        panicRecovery.inHook = true
        defer { panicRecovery.inHook = false }
        var tx = makeTx(at: now)
        let hookSink = PanicSink()
        PanicScope.$current.withValue(hookSink) { hook(&state, report, &tx) }
        guard !hookSink.hasPanic, tx.reportedPanic == nil else { return }
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: true, why: CommitWhy.dirty, countAsInput: false)
    }

    /// Wraps a commit's view/measure passes (`measure_view` + `catch_unwind`): a view-phase panic
    /// (view, memo, virtual rows) recorded during `body` latches the fallback and re-runs `body`
    /// so this same commit mounts the fallback UI; `onPanic` is delivered afterwards
    /// (`flush_pending_panic_hook`). A clean build notes `HealthyBuild`.
    internal func guardViewPanics(at commitAt: Double, _ body: () -> Void) {
        guard panicRecovery.enabled else {
            body()
            return
        }
        // The commit's `at` is the coalesced event time; recovery runs on the runtime clock
        // (`now_clock()`), which a frame has already advanced to its own time.
        let now = max(commitAt, currentTime)
        let sink = panicRecovery.sink
        _ = sink.take()
        PanicScope.$current.withValue(sink) { body() }
        if let message = sink.take() {
            panicRecovery.caughtInFrame = true
            let effects = PanicRecovery.step(&panicRecovery.state, .panicked(phase: .view, message: message, now: now))
            if effects.contains(.notifyApp) { panicRecovery.pendingNotify = panicRecovery.report }
            if effects.contains(.rebuild) {
                memo.invalidateAll()
                cachedResizeBuild = nil
                pendingResizeRelayout = false
                pendingGrowthRelayout = false
                stateUnchangedSinceBuild = false
            }
            // Mount the fallback in this commit. The fallback builders run under their own scopes.
            PanicScope.$current.withValue(sink) { body() }
            _ = sink.take()
        } else if !panicRecovery.isPanicked {
            _ = PanicRecovery.step(&panicRecovery.state, .healthyBuild(now: now))
        }
        if let report = panicRecovery.pendingNotify {
            panicRecovery.pendingNotify = nil
            invokeOnPanic(report, at: now)
        }
    }

    /// Hook at the top of the view build: while panicked returns the fallback root instead of
    /// calling the app's view (so a broken view is not re-run every frame); after a view panic
    /// earlier in the same commit returns an empty placeholder (the rest of a Rust build would
    /// have unwound). Returns `nil` to build the app's view normally.
    internal func panicFallbackRoot(cx: inout Cx<State>) -> El<State>? {
        if let report = panicRecovery.report {
            return buildPanicFallback(report, cx: &cx)
        }
        if panicRecovery.sink.hasPanic { return el() }
        return nil
    }

    private func buildPanicFallback(_ report: PanicReport, cx: inout Cx<State>) -> El<State> {
        if let fallback = panicRecovery.fallback {
            let fallbackSink = PanicSink()
            let root = PanicScope.$current.withValue(fallbackSink) { fallback(state, report, &cx) }
            if !fallbackSink.hasPanic { return root }
        }
        return Self.defaultPanicFallbackView(report, dark: systemDark)
    }

    /// Built-in plain fallback UI rendered when a window with panic recovery enabled catches a
    /// panic and has no custom fallback view (or when the custom fallback itself panics;
    /// `default_fallback_view`).
    internal static func defaultPanicFallbackView(_ report: PanicReport, dark: Bool) -> El<State> {
        let bg = dark ? oklch(0.19, 0.005, 260.0) : oklch(0.97, 0.003, 260.0)
        let card = dark ? oklch(0.24, 0.006, 260.0) : Color.white
        let border = dark ? oklcha(1.0, 0.0, 0.0, 0.12) : oklcha(0.0, 0.0, 0.0, 0.12)
        let fg = dark ? oklch(0.95, 0.004, 260.0) : oklch(0.18, 0.006, 260.0)
        let muted = dark ? oklch(0.75, 0.008, 260.0) : oklch(0.48, 0.008, 260.0)
        let primaryBg = dark ? oklch(0.94, 0.004, 260.0) : oklch(0.20, 0.006, 260.0)
        let primaryFg = dark ? oklch(0.16, 0.005, 260.0) : Color.white
        let secondaryBg = dark ? oklcha(1.0, 0.0, 0.0, 0.08) : oklcha(0.0, 0.0, 0.0, 0.06)

        let heading = report.isRepeat
            ? "Something keeps going wrong in this window"
            : "Something went wrong in this window"
        let details = report.details

        let reload: El<State> = el()
            .key("rune-panic-reload")
            .px(14)
            .py(8)
            .rounded(6)
            .bg(primaryBg)
            .onClick { (_: inout State, tx: inout Tx) in
                tx.instant()
                tx.recoverPanic()
            }
            .child(text("Reload").size(13).weight(600).color(primaryFg))
        let copy: El<State> = el()
            .key("rune-panic-copy")
            .px(14)
            .py(8)
            .rounded(6)
            .bg(secondaryBg)
            .border(1, border)
            .onClick { (_: inout State, tx: inout Tx) in tx.copyText(details) }
            .child(text("Copy details").size(13).weight(500).color(fg))
        let cardEl: El<State> = col()
            .key("rune-panic-card")
            .maxW(480)
            .p(20)
            .gap(12)
            .bg(card)
            .rounded(10)
            .border(1, border)
            .child(text(heading).key("rune-panic-heading").size(16).weight(600).color(fg).wrap(.wrap))
            .child(text(details).key("rune-panic-details").size(13).weight(400).mono().color(muted).wrap(.wrap).selectable(true))
            .child(row().key("rune-panic-actions").gap(8).child(reload).child(copy))
        return col()
            .key("rune-panic-fallback")
            .wFull()
            .hFull()
            .center()
            .p(24)
            .bg(bg)
            .child(cardEl)
    }
}

// MARK: - App / WindowSpec builders (`app/hooks.rs`, `window/spec.rs`)

extension App {
    /// Opts this window into catching recoverable panics in its view, virtual row builders,
    /// `poll`, event handlers, and update callbacks (off by default; `App::recover_panics`).
    /// See `Runtime.recoverPanics(_:)` and the Swift failure mapping in `PanicRecovery.swift`.
    public func recoverPanics(_ enabled: Bool) -> App<State> {
        var copy = self
        copy.panicRecoveryConfig = copy.panicRecoveryConfig.recoverPanics(enabled)
        return copy
    }

    /// Opts this window into panic recovery with a custom fallback view
    /// (`App::recover_panics_with`).
    public func recoverPanicsWith(_ fallback: @escaping PanicRecoveryConfig<State>.Fallback) -> App<State> {
        var copy = self
        copy.panicRecoveryConfig = copy.panicRecoveryConfig.recoverPanicsWith(fallback)
        return copy
    }

    /// Registers a callback for panics this window catches, enabling recovery (`App::on_panic`).
    public func onPanic(_ hook: @escaping PanicRecoveryConfig<State>.Hook) -> App<State> {
        var copy = self
        copy.panicRecoveryConfig = copy.panicRecoveryConfig.onPanic(hook)
        return copy
    }
}

extension AppWindowSpec {
    /// Opts this window into panic recovery, like `App.recoverPanics(_:)` (`WindowSpec::recover_panics`).
    public func recoverPanics(_ enabled: Bool) -> AppWindowSpec<State> {
        mapPanicRecovery({ $0.recoverPanics(enabled) }, runtime: { $0.recoverPanics(enabled) })
    }

    /// Opts this window into panic recovery with a custom fallback view, like
    /// `App.recoverPanicsWith(_:)` (`WindowSpec::recover_panics_with`).
    public func recoverPanicsWith(_ fallback: @escaping PanicRecoveryConfig<State>.Fallback) -> AppWindowSpec<State> {
        mapPanicRecovery({ $0.recoverPanicsWith(fallback) }, runtime: { $0.recoverPanicsWith(fallback) })
    }

    /// Registers a callback when this window catches a panic, like `App.onPanic(_:)`
    /// (`WindowSpec::on_panic`).
    public func onPanic(_ hook: @escaping PanicRecoveryConfig<State>.Hook) -> AppWindowSpec<State> {
        mapPanicRecovery({ $0.onPanic(hook) }, runtime: { $0.onPanic(hook) })
    }

    private func mapPanicRecovery(
        _ config: (PanicRecoveryConfig<State>) -> PanicRecoveryConfig<State>,
        runtime apply: @escaping (Runtime<State>) -> Void
    ) -> AppWindowSpec<State> {
        var copy = self
        #if os(Windows) || os(Linux) || os(macOS)
        if var builder = copy.desktopBuilder {
            builder.panicRecoveryConfig = config(builder.panicRecoveryConfig)
            copy.desktopBuilder = builder
        }
        #endif
        let prior = copy.configureRuntime
        copy.configureRuntime = { rtObj in
            prior?(rtObj)
            if let rt = rtObj as? Runtime<State> { apply(rt) }
        }
        return copy
    }
}
