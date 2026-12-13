// rune-core/src/vector/lottie/control.rs
import Foundation
import RuneMotion

/// A shared transport. Snapshotting callback lists and player state under the lock
/// lets a completion handler seek or restart the same animation synchronously.
public final class LottieControl: @unchecked Sendable {
    public let rev = LiveRev()
    public let animation: LottieAnimation
    private let lock = NSLock()
    private var player: LottiePlayer
    private var callbacks: [@Sendable () -> Void] = []

    public convenience init(_ animation: LottieAnimation) { self.init(player: LottiePlayer(animation)) }
    public init(player: LottiePlayer) {
        self.animation = player.animation
        self.player = player
    }
    public static func fromPlayer(_ player: LottiePlayer) -> LottieControl { LottieControl(player: player) }
    public var isPlaying: Bool { lock.withLock { player.isPlaying } }
    public var isLooping: Bool { lock.withLock { player.isLooping } }
    public var isCompleted: Bool { lock.withLock { player.isCompleted } }
    public var speed: Float { lock.withLock { player.speed } }
    public var currentFrame: Double { lock.withLock { player.currentFrame } }
    public var positionSecs: Double { lock.withLock { player.positionSecs } }
    public var progress: Float { lock.withLock { player.progress } }

    public func play() { lock.withLock { player.play() } }
    public func pause() { lock.withLock { player.pause() } }
    public func stop() {
        lock.withLock { player.stop() }
        rev.bump()
    }
    public func setLooping(_ value: Bool) { lock.withLock { player.setLooping(value) } }
    public func setLoopMode(_ mode: AnimLoop) { lock.withLock { player.setLoopMode(mode) } }
    public func setSpeed(_ speed: Float) { lock.withLock { player.setSpeed(speed) } }
    public func setRate(_ rate: AnimRate) { lock.withLock { player.setRate(rate) } }
    public func setFps(_ fps: Float) { lock.withLock { player.setFps(fps) } }
    public func setReducedMotionFrame(_ frame: Double) { lock.withLock { player.setReducedMotionFrame(frame) } }
    public func seekSecs(_ seconds: Double) {
        lock.withLock { player.seekSecs(seconds) }
        rev.bump()
    }
    public func seekFrame(_ frame: Double) {
        lock.withLock { player.seekFrame(frame) }
        rev.bump()
    }
    public func seekProgress(_ progress: Float) {
        lock.withLock { player.seekProgress(progress) }
        rev.bump()
    }
    public func setSegmentFrames(_ from: Double, _ to: Double) {
        lock.withLock { player.setSegmentFrames(from, to) }
        rev.bump()
    }
    @discardableResult
    public func playMarker(_ name: String) -> Bool {
        let found = lock.withLock { player.playMarker(name) }
        if found { rev.bump() }
        return found
    }
    public func clearSegment() {
        lock.withLock { player.clearSegment() }
        rev.bump()
    }
    public func onComplete(_ callback: @escaping @Sendable () -> Void) {
        lock.withLock { callbacks.append(callback) }
    }
    @discardableResult
    public func step(_ now: Double, reducedMotion: Bool = false, visible: Bool = true) -> LottieStep {
        notify(lock.withLock { player.step(now, reducedMotion: reducedMotion, visible: visible) })
    }
    @discardableResult
    public func stepWithProgress(_ progress: Live<Float>, _ now: Double,
                                 reducedMotion: Bool = false, visible: Bool = true) -> LottieStep {
        notify(lock.withLock { player.stepWithProgress(progress, now, reducedMotion: reducedMotion, visible: visible) })
    }
    private func notify(_ step: LottieStep) -> LottieStep {
        if step.changed { rev.bump() }
        if step.completed {
            let snapshot = lock.withLock { callbacks }
            for callback in snapshot { callback() }
        }
        return step
    }
    public func sampleIntoIn(_ viewport: Vec2, fit: VectorFit, _ out: inout Shape) {
        lock.withLock { player }.sampleIntoIn(viewport, fit: fit, &out)
    }
    public func sampleShape() -> Shape { lock.withLock { player }.sampleShape() }
}
