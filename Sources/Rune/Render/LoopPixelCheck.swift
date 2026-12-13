import Foundation

/// Reports whether any retained loop frame differed from its full redraw.
/// The check is opt-in because it allocates a second target and two readbacks.
public func loopPixelCheckFailed() -> Bool {
    LoopPixelMonitor.enabled && LoopPixelMonitor.failed
}

struct LoopPixelDifference: Equatable, Sendable {
    var differing = 0
    var overTwo = 0
    /// Half-open device-pixel x/y bounds of differences greater than 2/255.
    var bounds: SIMD4<Int>?

    /// The compared images have identical formats. Component order is
    /// immaterial, but padding at the end of each row must not be compared.
    static func measure(kept: UnsafeRawBufferPointer, whole: UnsafeRawBufferPointer,
                        width: Int, height: Int, rowBytes: Int) -> Self? {
        guard width > 0, height > 0, rowBytes > 0, width <= rowBytes / 4,
              height <= kept.count / rowBytes, height <= whole.count / rowBytes,
              let a = kept.baseAddress, let b = whole.baseAddress else { return nil }
        var result = Self()
        var left = width, top = height, right = 0, bottom = 0
        for y in 0..<height {
            let row = rowBytes * y
            if memcmp(a + row, b + row, width * 4) == 0 { continue }
            for x in 0..<width {
                let i = row + x * 4
                if kept.loadUnaligned(fromByteOffset: i, as: UInt32.self)
                    == whole.loadUnaligned(fromByteOffset: i, as: UInt32.self) { continue }
                result.differing += 1
                for j in i..<(i + 4) where abs(Int(kept[j]) - Int(whole[j])) > 2 {
                    result.overTwo += 1
                    left = min(left, x)
                    top = min(top, y)
                    right = max(right, x + 1)
                    bottom = max(bottom, y + 1)
                    break
                }
            }
        }
        if result.overTwo > 0 { result.bounds = [left, top, right, bottom] }
        return result
    }
}

/// One counter per renderer. The process-wide failure latch also covers
/// windows whose renderer has already been dropped before the event loop exits.
final class LoopPixelMonitor: @unchecked Sendable {
    static let enabled = ProcessInfo.processInfo.environment["RUNE_LOOP_CHECK"] == "2"
    private static let failureLock = NSLock()
    private nonisolated(unsafe) static var failure = false
    static var failed: Bool { failureLock.withLock { failure } }

    struct Report: Equatable, Sendable {
        var checked: UInt64 = 0
        var differed: UInt64 = 0
        var last: LoopPixelDifference?
    }

    static func configured() -> LoopPixelMonitor? {
        guard enabled else { return nil }
        #if DEBUG || RUNE_FRAME_PROFILE
        let spoil = ProcessInfo.processInfo.environment["RUNE_LOOP_CHECK_SPOIL"] == "1"
        #else
        let spoil = false
        #endif
        return LoopPixelMonitor(spoil: spoil, publish: true)
    }

    let spoil: Bool
    private let publish: Bool
    private let lock = NSLock()
    private var counters = Report()
    var report: Report { lock.withLock { counters } }

    init(spoil: Bool = false, publish: Bool = false) {
        self.spoil = spoil
        self.publish = publish
    }

    func record(_ difference: LoopPixelDifference, rects: [SIMD4<UInt32>]) {
        let counts = lock.withLock {
            counters.checked &+= 1
            if difference.differing > 0 { counters.differed &+= 1 }
            counters.last = difference
            return counters
        }
        guard publish else { return }
        if difference.differing > 0 {
            Self.failureLock.withLock { Self.failure = true }
            let extent = difference.bounds.map { " within [\($0.x), \($0.y), \($0.z), \($0.w)]" } ?? ""
            RuneStandardIO.error("rune: loop pixel check: \(difference.differing) pixels differ from the whole frame, \(difference.overTwo) by more than 2/255\(extent), frame rectangles \(rects)\n")
        }
        if counts.checked.isMultiple(of: 240) { log(counts) }
    }

    private func log(_ report: Report, suffix: String = "") {
        RuneStandardIO.error("rune: loop pixel check: \(report.checked) loop-only frames compared with whole frames, \(report.differed) differ\(suffix)\n")
    }

    deinit {
        if publish && counters.checked > 0 { log(counters, suffix: " (at the end)") }
    }
}
