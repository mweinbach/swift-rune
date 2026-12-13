// rune-psychoscript/src/error.rs
import Foundation

public enum ErrorKind: String, Sendable, Equatable {
    case syntax, runtime, timeout, memory, missing
}

public struct ScriptError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    public let kind: ErrorKind
    public let message: String

    public init(_ kind: ErrorKind, _ message: String) {
        self.kind = kind
        self.message = message
    }
    public var summary: String { String(message.prefix { !$0.isNewline }) }
    public var description: String { message }
    public var errorDescription: String? { message }
    public static func runtime(_ message: String) -> Self { Self(.runtime, message) }
    public static func typeError(_ message: String) -> Self { Self(.runtime, "TypeError: " + message) }
    public static func syntax(_ message: String) -> Self { Self(.syntax, message) }
    public static func missing(_ message: String) -> Self { Self(.missing, message) }

    static let memory = Self(.memory, "Script memory limit exceeded")
    static let timeout = Self(.timeout, "Script time limit exceeded")
    static func from(_ error: any Error) -> Self {
        error as? Self ?? .runtime(String(describing: error))
    }
}
public typealias JsError = ScriptError
public typealias JsResult<T> = Result<T, JsError>
