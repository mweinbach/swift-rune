import Foundation

// MARK: - Startup GPU Memory Policy (`crates/rune-gpu/src/memory.rs`)

/// Clamped representation of `GpuMemoryPolicy` for D3D12/Vulkan suballocators (`wgpu::MemoryHints`).
public enum GpuMemoryHints: Sendable, Equatable, Hashable {
    case memoryUsage
    case performance
    case manual(suballocatedDeviceMemoryBlockSize: Range<UInt64>)
}

public extension GpuMemoryPolicy {
    /// Clamps `range` so its lower bound is at least 1 byte and `end >= start`, preventing empty
    /// zero-byte or inverted bounds from panicking suballocators.
    static func normalizeBlockSize(_ range: Range<UInt64>) -> Range<UInt64> {
        let start = max(range.lowerBound, 1)
        let end = max(range.upperBound, start)
        return start..<end
    }

    /// Returns the normalized policy with clamped `manual` bounds.
    var normalized: GpuMemoryPolicy {
        switch self {
        case .memoryUsage:
            return .memoryUsage
        case .performance:
            return .performance
        case let .manual(blockSize):
            return .manual(blockSize: Self.normalizeBlockSize(blockSize))
        }
    }

    /// Converts this policy to `GpuMemoryHints`, clamping degenerate `manual` ranges safely.
    var hints: GpuMemoryHints {
        switch self {
        case .memoryUsage:
            return .memoryUsage
        case .performance:
            return .performance
        case let .manual(blockSize):
            return .manual(suballocatedDeviceMemoryBlockSize: Self.normalizeBlockSize(blockSize))
        }
    }
}

/// Process-wide startup GPU memory suballocation policy store (`crates/rune-gpu/src/memory.rs`).
public final class GpuMemoryPolicyStore: @unchecked Sendable {
    public static let shared = GpuMemoryPolicyStore()

    private let lock = NSLock()
    private var policy: GpuMemoryPolicy = .memoryUsage

    public init(initial: GpuMemoryPolicy = .memoryUsage) {
        self.policy = initial
    }

    /// Sets the startup GPU memory policy for devices created from now on.
    ///
    /// Returns `true` when the effective (normalized) policy changed, so a caller with a prewarmed
    /// or parked GPU built under the previous policy can discard or restart it.
    @discardableResult
    public func choose(_ next: GpuMemoryPolicy) -> Bool {
        lock.withLock {
            let changed = policy.normalized != next.normalized
            policy = next
            return changed
        }
    }

    /// Returns the currently configured startup GPU memory policy.
    public func current() -> GpuMemoryPolicy {
        lock.withLock { policy }
    }

    /// Returns the clamped hints for the currently configured startup policy.
    public func hints() -> GpuMemoryHints {
        current().hints
    }
}

/// Sets the process-wide startup GPU memory suballocation policy (`rune::set_gpu_memory_policy`).
@discardableResult
public func setGpuMemoryPolicy(_ policy: GpuMemoryPolicy) -> Bool {
    GpuMemoryPolicyStore.shared.choose(policy)
}

/// Returns the currently configured process-wide startup GPU memory policy.
public func currentGpuMemoryPolicy() -> GpuMemoryPolicy {
    GpuMemoryPolicyStore.shared.current()
}
