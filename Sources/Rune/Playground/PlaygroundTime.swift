import Foundation

/// Playback edits multiply a story's authored scale. Keep the unmodified
/// value across commits so repeated rebuilds do not compound the multiplier.
struct PlaygroundStageTime {
    static let presets: [(label: String, title: String, factor: Float)] = [
        ("1×", "1×  Normal", 1), ("½×", "½×  0.5×", 0.5),
        ("¼×", "¼×  0.25×", 0.25), ("⅒×", "⅒×  0.1×", 0.1),
    ]
    static let frame: Double = 1 / 60
    private(set) var scale = 0
    private(set) var paused = false
    private(set) var pendingSteps: UInt32 = 0
    private(set) var storyScale: Float = 1
    var label: String { Self.presets[scale].label }
    var isDefault: Bool { scale == 0 && !paused }
    var unpausedScale: Float { min(8, max(0, storyScale * Self.presets[scale].factor)) }
    var composedScale: Float { paused ? 0 : unpausedScale }

    mutating func setScale(_ index: Int) {
        if Self.presets.indices.contains(index) { scale = index }
    }

    mutating func setPaused(_ paused: Bool) {
        self.paused = paused
        if !paused { pendingSteps = 0 }
    }

    mutating func step() {
        if paused && pendingSteps < UInt32.max { pendingSteps += 1 }
    }

    mutating func reset() {
        scale = 0
        setPaused(false)
    }

    mutating func setStoryScale(_ factor: Float) {
        if factor.isFinite { storyScale = min(8, max(0, factor)) }
    }

    mutating func resetStory(_ factor: Float) {
        setStoryScale(factor)
        pendingSteps = 0
    }

    mutating func takeStep(open: Bool) -> Double {
        defer { pendingSteps = 0 }
        guard open && paused else { return 0 }
        return Double(pendingSteps) * Self.frame * Double(unpausedScale)
    }
}

extension Runtime {
    func takePlaygroundStep() -> Double {
        guard let live = playgroundLive else { return 0 }
        return live.time.takeStep(open: live.isOpen)
    }
}
