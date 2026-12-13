// rune-psychoscript/src/workers/budget.rs
import Foundation

public struct CompletionLimits: Sendable, Equatable {
    public static let defaultMaxEntries = 64
    public static let defaultMaxBytes = 256 << 20
    public static let `default` = Self()
    public let maxEntries: Int
    public let maxBytes: Int
    public init(maxEntries: Int = defaultMaxEntries, maxBytes: Int = defaultMaxBytes) {
        self.maxEntries = max(0, maxEntries)
        self.maxBytes = max(0, maxBytes)
    }
}

public struct CompletionUsage: Sendable, Equatable {
    public internal(set) var entries: Int
    public internal(set) var bytes: Int
    public init(entries: Int = 0, bytes: Int = 0) { self.entries = entries; self.bytes = bytes }
}

public enum BudgetExceeded: Error, Equatable, Sendable, CustomStringConvertible {
    case entries(limit: Int)
    case bytes(requested: Int, used: Int, limit: Int)
    public var description: String {
        switch self {
        case .entries(let limit): "binary completion entry budget exceeded (limit \(limit))"
        case .bytes(let requested, let used, let limit):
            "binary completion byte budget exceeded (requested \(requested), used \(used), limit \(limit))"
        }
    }
}
public enum CompleteError: Error, Sendable, CustomStringConvertible {
    case closed
    case budgetExceeded(completer: Completer, reason: BudgetExceeded)
    public var description: String {
        switch self {
        case .closed: "completion queue closed or VM generation stale"
        case .budgetExceeded(_, let reason): reason.description
        }
    }
}

/// Keep charges live until the consumer finishes processing the payload,
/// including entries removed from the queue but still on the dispatch stack.
final class CompletionBudget: @unchecked Sendable {
    let limits: CompletionLimits
    private let lock = NSLock()
    private var current = CompletionUsage()
    init(_ limits: CompletionLimits) { self.limits = limits }
    var usage: CompletionUsage { lock.withLock { current } }
    func reserve(_ count: Int) -> Result<Charge, BudgetExceeded> {
        lock.withLock {
            guard limits.maxEntries > 0 else { return .failure(.entries(limit: 0)) }
            guard count <= limits.maxBytes - current.bytes else {
                return .failure(.bytes(requested: count, used: current.bytes, limit: limits.maxBytes))
            }
            guard current.entries < limits.maxEntries else {
                return .failure(.entries(limit: limits.maxEntries))
            }
            current.entries += 1
            current.bytes += count
            return .success(Charge(self, count))
        }
    }
    final class Charge: Sendable {
        let budget: CompletionBudget
        let count: Int
        fileprivate init(_ budget: CompletionBudget, _ count: Int) {
            self.budget = budget
            self.count = count
        }
        deinit {
            budget.lock.withLock {
                budget.current.entries -= 1
                budget.current.bytes -= count
            }
        }
    }
}
