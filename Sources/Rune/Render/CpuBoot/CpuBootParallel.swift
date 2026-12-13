import Foundation

/// The executor joins every worker before the caller resumes mutating
/// the array. Under the queue lock each worker claims a disjoint range.
private final class CpuBootPartitions<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let storage: UnsafeMutableBufferPointer<Element>
    private let end: Int
    private let chunk: Int
    private var cursor: Int

    init(_ buffer: UnsafeMutableBufferPointer<Element>, range: Range<Int>, chunk: Int) {
        storage = buffer
        cursor = range.lowerBound
        end = range.upperBound
        self.chunk = chunk
    }

    private func take() -> Range<Int>? {
        lock.lock()
        defer { lock.unlock() }
        guard cursor < end else { return nil }
        let first = cursor
        cursor = min(end, cursor + chunk)
        return first..<cursor
    }

    func fill(_ element: @Sendable (Int) -> Element) {
        while let range = take() {
            for i in range { storage[i] = element(i) }
        }
    }
}

enum CpuBootParallel {
    static let instanceThreshold = 2048
    static let instanceChunk = 512
    static let binnedThreshold = 4096
    static let tileChunk = 16

    static func fill<Element: Sendable>(
        _ storage: inout [Element], range: Range<Int>, chunk: Int, exec: any CpuBootExec,
        _ element: @Sendable (Int) -> Element
    ) {
        precondition(range.lowerBound >= 0 && range.upperBound <= storage.count && chunk > 0)
        storage.withUnsafeMutableBufferPointer { buffer in
            let partitions = CpuBootPartitions(buffer, range: range, chunk: chunk)
            exec.run { partitions.fill(element) }
        }
    }
}
