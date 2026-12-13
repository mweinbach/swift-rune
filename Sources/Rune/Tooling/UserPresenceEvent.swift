import Foundation

/// A replayable headless answer. No native prompt is presented by a script.
public enum UserPresenceEvent: Equatable, Sendable {
    case success
    case failure(UserPresenceError)

    public var result: UserPresenceResult {
        switch self {
        case .success: .success(())
        case .failure(let error): .failure(error)
        }
    }

    static func parse(_ event: [String: Any]) throws -> Self {
        guard let status = event["status"] as? String else {
            throw ToolingError.invalidArgument("user-presence needs a \"status\"")
        }
        if event["message"] != nil && !(event["message"] is String) {
            throw ToolingError.invalidArgument("user-presence \"message\" must be a string")
        }
        let message = event["message"] as? String
        switch status {
        case "ok": return .success
        case "cancelled", "cancel": return .failure(.cancelled)
        case "unavailable": return .failure(.unavailable)
        case "not-enrolled": return .failure(.notEnrolled)
        case "locked-out": return .failure(.lockedOut)
        case "timeout": return .failure(.failed(message ?? "authentication timed out"))
        case "failed": return .failure(.failed(message ?? "user presence verification failed"))
        default: throw ToolingError.invalidArgument("unknown user-presence status \"\(status)\"")
        }
    }
}
