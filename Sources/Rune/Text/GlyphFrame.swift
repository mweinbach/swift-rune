// rune-text/src/system/frame.rs
import Foundation

extension TextSystem {
    /// Start a fresh batch of direct glyph placements. Quads from a previous
    /// batch are no longer valid. A Runtime advances this state automatically.
    public func beginFrame() {
        _ = beginFramePinned(0)
    }

    /// Preserve captured glyph pages and their outline records together.
    /// The result is the delay until the glyph mask cache needs an idle poll.
    @discardableResult
    public func beginFramePinned(_ pinnedMask: UInt32) -> TimeInterval? {
        beginFrameWithPins(pinnedMask, pinnedMask != 0)
    }

    /// A retained texture layer can pin pages without retaining outline IDs.
    /// Direct outline draws stay pinned through the first resting frame.
    @discardableResult
    public func beginFrameWithPins(_ pinnedPages: UInt32, _ pinOutlines: Bool) -> TimeInterval? {
        _ = beginPlacementFrame(pinnedPages, pinOutlines)
        let wake = maskCacheFrame(true)
        beginOutlineFrame()
        glyphCache.beginFrame()
        updateGlyphEmission { $0 = GlyphEmission() }
        beginIconFrame()
        return wake
    }

    /// Hosts also need to retire their retained node placements when a page
    /// generation changes, and account for the cache timer in their own turn.
    internal func beginPlacementFrame(_ pinnedPages: UInt32, _ pinOutlines: Bool) -> Bool {
        applyFrameSmoothing()
        guard glyphAtlas.beginFrame(pinnedMask: pinnedPages, pinOutlines: pinOutlines || !outlinePaths.isEmpty) else {
            return false
        }
        forgetRasterState()
        clearLayoutCaches()
        return true
    }
}
