import Foundation

// MARK: - Primary Uber Shader Error-Scope Checks (`crates/rune/src/render/shader_check.rs`)

/// Why creating the last-resort uber shader or pipeline failed, separating transient OOM pressure
/// from a driver/validation rejection so the adapter fallback chain knows whether to move on.
public enum ShaderErrorKind: String, Sendable, Equatable, Hashable, Codable {
    case rejected
    case outOfMemory

    public var fallbackFailure: GpuFallbackFailure {
        switch self {
        case .rejected: return .shaderRejected
        case .outOfMemory: return .outOfMemory
        }
    }
}

/// Structured failure from building the renderer's last-resort shader or pipeline.
public struct ShaderError: Error, Sendable, Equatable, CustomStringConvertible {
    public var kind: ShaderErrorKind
    public var message: String

    public init(kind: ShaderErrorKind, message: String) {
        self.kind = kind
        self.message = message
    }

    public var description: String { message }
}

/// Classifies the first captured GPU error scope result, prioritizing out-of-memory over internal
/// or validation shader rejections (`shader_check::classify_scope_error`).
public func classifyScopeError(
    memory: GpuCapturedError?,
    internal internalError: GpuCapturedError?,
    validation: GpuCapturedError?
) -> ShaderError? {
    if let error = memory {
        return ShaderError(
            kind: .outOfMemory,
            message: "the GPU ran out of memory building Rune's shader: \(error)"
        )
    }
    if let error = internalError ?? validation {
        let kind: ShaderErrorKind = error.filter == .outOfMemory ? .outOfMemory : .rejected
        return ShaderError(
            kind: kind,
            message: "the GPU rejected Rune's shader: \(error)"
        )
    }
    return nil
}

extension GpuErrorScopeStack {
    /// Check the complete shader build, including errors reported before
    /// a driver throws. Pop every scope before returning or throwing.
    public func checkedSync<Value>(_ build: () throws -> Value) throws -> Value {
        let (result, errors) = withErrorScopes { Result(catching: build) }
        if let error = classifyScopeError(memory: errors.memory,
                                          internal: errors.internal,
                                          validation: errors.validation) {
            throw error
        }
        return try result.get()
    }
}

/// Async primary-shader check answer slot (`None` while pending, `Some(nil)` when accepted,
/// `Some(reason)` when rejected).
public final class UberCheckAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var resolved: Bool = false
    private var errorReason: String?

    public init() {}

    /// Deliver the answer before waking the current host. A host can
    /// replace the callback while the driver still owns the completion.
    public static func popScopeAnswer(
        wake: Waker,
        pop: (@escaping @Sendable (String?) -> Void) -> Void
    ) -> UberCheckAnswer {
        let answer = UberCheckAnswer()
        pop { error in
            answer.resolve(error: error)
            wake.wake()
        }
        return answer
    }

    public func resolve(error: String?) {
        lock.withLock {
            resolved = true
            errorReason = error
        }
    }

    public var hasAnswer: Bool {
        lock.withLock { resolved }
    }

    public func take() -> (answered: Bool, error: String?) {
        lock.withLock {
            guard resolved else { return (false, nil) }
            resolved = false
            let err = errorReason
            errorReason = nil
            return (true, err)
        }
    }
}

/// Health state machine for the renderer's primary uber shader and pipeline (`shader_check::UberCheck`).
public enum UberCheck: Sendable {
    case ready
    case checking(attempt: UInt64, answer: UberCheckAnswer)
    case failed(reason: String)

    public var isChecking: Bool {
        if case .checking = self { return true }
        return false
    }

    public var hasAnswer: Bool {
        guard case let .checking(_, answer) = self else { return false }
        return answer.hasAnswer
    }

    public var failedReason: String? {
        if case let .failed(reason) = self { return reason }
        return nil
    }

    public func pollAnswered() -> UberCheckEvent? {
        guard case let .checking(attempt, answer) = self else { return nil }
        let taken = answer.take()
        guard taken.answered else { return nil }
        return .answered(attempt: attempt, error: taken.error)
    }

    @discardableResult
    public mutating func step(nextSeq: inout UInt64, event: UberCheckEvent) -> [UberCheckEffect] {
        switch (self, event) {
        case (.failed, _):
            return []
        case (_, let .started(answer)):
            nextSeq &+= 1
            self = .checking(attempt: nextSeq, answer: answer)
            return []
        case let (.checking(attempt, _), .answered(answered, error)) where attempt == answered:
            if let error {
                self = .failed(reason: error)
                return [.fail(error)]
            } else {
                self = .ready
                return []
            }
        default:
            return []
        }
    }
}

public enum UberCheckEvent: Sendable {
    case started(UberCheckAnswer)
    case answered(attempt: UInt64, error: String?)
}

public enum UberCheckEffect: Sendable, Equatable {
    case fail(String)
}

#if DEBUG
/// Exercise the real shader compiler's failure path without changing
/// global caches or injecting an error into a different thread's build.
enum ShaderRefusal {
    @TaskLocal static var classic = false
    @TaskLocal static var windfoil = false

    static func withUberShadersRefused<Value>(_ refuse: Bool, _ body: () throws -> Value) rethrows -> Value {
        try $classic.withValue(refuse) { try $windfoil.withValue(refuse, operation: body) }
    }

    static let invalidGLSL = "void main() { missing_symbol(); }"
    static let invalidMSL = "#include <metal_stdlib>\nusing namespace metal;\nfragment float4 fs() { return missing_symbol; }"
}
#endif
