// crates/rune/src/runtime/frame/motion.rs and motion/tracks/reveals.rs

extension Runtime {
    /// Wake rate for a streaming word reveal when it is the only animation.
    /// Zero uses the display rate. Changing the cap never restarts a fade.
    public var revealFps: Float { wordRevealStore.fps }

    public func setRevealFps(_ fps: Float) {
        let next = normalizeFpsCap(fps)
        guard next != wordRevealStore.fps else { return }
        wordRevealStore.fps = next
        wordRevealStore.wake = nil
        guard wordRevealStore.fading, liveVisible, timeScale > 0 else { return }
        // The old timer may be the only outstanding work. Keep the host
        // awake across a change even before it has had a chance to redraw.
        if next == 0 {
            isAnimating = true
            animSources |= AnimSource.reveal
        } else if !isAnimating {
            finishRevealMotion(at: currentTime)
        }
        waker.wake()
    }

    internal var hasCappedReveal: Bool {
        wordRevealStore.fading && revealFps > 0 && timeScale > 0
    }

    internal var revealWakeDeadline: Double? {
        liveVisible && hasCappedReveal ? wordRevealStore.wake : nil
    }

    /// Build-time loops, icon clocks and text fill can change the animation
    /// decision during paint. Let a fade share that frame stream when present.
    /// Otherwise the deadline uses wall seconds independently of motion speed.
    internal func finishRevealMotion(at now: Double) {
        wordRevealStore.wake = nil
        guard hasCappedReveal else { return }
        if isAnimating {
            animSources |= AnimSource.reveal
        } else if liveVisible {
            wordRevealStore.wake = max(now.nextUp, now + 1 / Double(revealFps))
        }
    }
}
