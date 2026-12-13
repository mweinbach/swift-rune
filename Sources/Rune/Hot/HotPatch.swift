// crates/rune/src/hot.rs
import Foundation

/// Typed function replacement for Swift applications. Install replacements on
/// the same UI thread as the runtime. Throw to reject an invocation and retry
/// its original implementation. Swift fatal errors cannot be unwound.
public final class HotPatch<Body> {
    public let name: String
    private let hub: HotPatchHub
    private var current: Body?

    public init(_ name: String, hub: HotPatchHub = .shared) {
        self.name = name
        self.hub = hub
        hub.enable()
    }

    public func install(_ replacement: Body?) {
        current = replacement
        hub.patched()
    }

    /// A view that falls back while building its tree must not mix a broken
    /// patch's children with the original implementations.
    private var active: Body? { HotDispatch.originalsOnly ? nil : current }

    public func view<State>(
        _ original: @escaping (State, inout Cx<State>) -> El<State>
    ) -> (State, inout Cx<State>) -> El<State> where Body == (State, inout Cx<State>) throws -> El<State> {
        { state, context in
            guard let body = self.active else { return original(state, &context) }
            return HotDispatch.view(self.name, state, &context, patch: body, original: original)
        }
    }

    /// Index-built rows keep their scoped memo keys when a patch fails.
    public func row<State>(
        _ original: @escaping (State, Int) -> El<State>
    ) -> (State, Int) -> El<State> where Body == (State, Int) throws -> El<State> {
        { state, index in
            guard let body = self.active else { return original(state, index) }
            do { return try HotDispatch.build { try body(state, index) } }
            catch {
                HotDispatch.report(self.name, error)
                return HotDispatch.$originalsOnly.withValue(true) { original(state, index) }
            }
        }
    }

    /// One immutable value, including the Waker passed to setup.
    public func value<Input, Result>(
        _ original: @escaping (Input) -> Result
    ) -> (Input) -> Result where Body == (Input) throws -> Result {
        { input in
            if let body = self.active {
                do { return try body(input) }
                catch { HotDispatch.report(self.name, error) }
            }
            return original(input)
        }
    }

    /// A turn-scope enter or leave hook.
    public func state<State, Result>(
        _ original: @escaping (inout State) -> Result
    ) -> (inout State) -> Result where Body == (inout State) throws -> Result {
        { state in
            if let body = self.active {
                do { return try body(&state) }
                catch { HotDispatch.report(self.name, error) }
            }
            return original(&state)
        }
    }

    public func hook<State, Result>(
        _ original: @escaping (inout State, inout Tx) -> Result
    ) -> (inout State, inout Tx) -> Result where Body == (inout State, inout Tx) throws -> Result {
        { state, tx in
            if let body = self.active {
                do { return try body(&state, &tx) }
                catch { HotDispatch.report(self.name, error) }
            }
            return original(&state, &tx)
        }
    }

    /// State and transaction are reborrowed. The event is evaluated once
    /// and kept alive for both attempts, including owned menu requests.
    public func event<State, Input, Result>(
        _ original: @escaping (inout State, Input, inout Tx) -> Result
    ) -> (inout State, Input, inout Tx) -> Result where Body == (inout State, Input, inout Tx) throws -> Result {
        { state, input, tx in
            if let body = self.active {
                do { return try body(&state, input, &tx) }
                catch { HotDispatch.report(self.name, error) }
            }
            return original(&state, input, &tx)
        }
    }
}

public typealias HotViewPatch<State> = HotPatch<(State, inout Cx<State>) throws -> El<State>>
public typealias HotRowPatch<State> = HotPatch<(State, Int) throws -> El<State>>
public typealias HotEventPatch<State, Event, Output> = HotPatch<(inout State, Event, inout Tx) throws -> Output>
public typealias HotHookPatch<State, Output> = HotPatch<(inout State, inout Tx) throws -> Output>

enum HotDispatch {
    @TaskLocal static var originalsOnly = false

    static func report(_ name: String, _ error: Error) {
        RuneStandardIO.error("rune-hot: patched \(name) failed (\(error)), calling the original\n")
    }

    static func build<R>(_ body: () throws -> R) rethrows -> R {
        guard let scope = MemoScope.current else { return try body() }
        return try scope.attemptingHotBuild(body)
    }

    /// Cx stores view defaults by value but shares collectors with nested
    /// views. Discard reads and writes contributed by a rejected build.
    static func view<State>(
        _ name: String, _ state: State, _ cx: inout Cx<State>,
        patch: (State, inout Cx<State>) throws -> El<State>,
        original: (State, inout Cx<State>) -> El<State>
    ) -> El<State> {
        guard !originalsOnly else { return original(state, &cx) }
        let collector = cx.layoutCollector
        let reads = collector.reads
        let viewport = collector.viewportRead
        let windowSize = collector.windowSizeRead
        let drag = collector.appDrag
        var proposed = cx
        proposed.envState.reads = CxReadsLog(copying: cx.envState.reads)
        do {
            let element = try build { try patch(state, &proposed) }
            cx = proposed
            return element
        } catch {
            collector.reads = reads
            collector.viewportRead = viewport
            collector.windowSizeRead = windowSize
            collector.appDrag = drag
            report(name, error)
            return $originalsOnly.withValue(true) { original(state, &cx) }
        }
    }
}
