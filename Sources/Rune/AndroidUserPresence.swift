// crates/rune/src/platform/android/presence.rs
import Foundation

enum AndroidAuthMode: Equatable, Sendable {
    case biometricPromptAPI30(allowDeviceCredential: Bool, useNegativeButton: Bool)
    case biometricPromptAPI29(allowDeviceCredential: Bool, useNegativeButton: Bool)
    case biometricPromptAPI28
    case keyguardCredential
    case unavailable
}

/// A one-shot request forwarded to the Android authentication UI.
public struct AndroidPresenceRequest: Equatable, Sendable {
    public let id: UInt64
    public let reason: String
    public let cancel: String?
    public let allowDeviceCredential: Bool

    init(id: UInt64, options: UserPresenceOptions) {
        self.id = id
        reason = options.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        cancel = options.effectiveCancel
        allowDeviceCredential = options.allowDeviceCredential
    }
}

enum AndroidUserPresence {
    static func plan(apiLevel: Int, allowDeviceCredential allow: Bool) -> AndroidAuthMode {
        switch apiLevel {
        case 30...: .biometricPromptAPI30(allowDeviceCredential: allow, useNegativeButton: !allow)
        case 29: .biometricPromptAPI29(allowDeviceCredential: allow, useNegativeButton: !allow)
        case 28: allow ? .keyguardCredential : .biometricPromptAPI28
        case 26...27 where allow: .keyguardCredential
        default: .unavailable
        }
    }

    static func biometricError(_ code: Int, message: String) -> UserPresenceError {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        switch code {
        case 5, 10: return .cancelled
        case 11, 14: return .notEnrolled
        case 1, 12, 15: return .unavailable
        case 7, 9: return .lockedOut
        case 3: return .failed(trimmed.isEmpty ? "authentication timed out" : trimmed)
        default: return .failed(trimmed.isEmpty ? "authentication failed (\(code))" : trimmed)
        }
    }

    static func decode(status: Int32, message: String? = nil) -> UserPresenceResult {
        switch status {
        case 0: return .success(())
        case 1: return .failure(.unavailable)
        case 2: return .failure(.notEnrolled)
        case 3: return .failure(.cancelled)
        case 4: return .failure(.lockedOut)
        case 5:
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failure(.failed(trimmed.isEmpty ? "Android user-presence verification failed" : trimmed))
        default: return .failure(.failed("unexpected Android user-presence status (\(status))"))
        }
    }

    struct Answer: Decodable {
        let requestID: String
        let status: Int32
        let message: String?
        let biometricErrorCode: Int?
    }

    static func answer(_ data: Data) -> (id: UInt64, result: UserPresenceResult)? {
        guard let reply = try? JSONDecoder().decode(Answer.self, from: data),
              let id = UInt64(reply.requestID) else { return nil }
        let result: UserPresenceResult
        if let error = reply.biometricErrorCode {
            result = .failure(biometricError(error, message: reply.message ?? ""))
        } else {
            result = decode(status: reply.status, message: reply.message)
        }
        return (id, result)
    }

    /// An answer from a closed prompt must never resolve a newly opened one.
    static func deliver<State>(to runtime: Runtime<State>, data: Data) -> Bool {
        guard let reply = answer(data), runtime.presenceQueue?.pending?.showing == true else { return false }
        return runtime.answerUserPresence(reply.id, reply.result)
    }
}
