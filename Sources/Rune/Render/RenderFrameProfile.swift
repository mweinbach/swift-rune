import Foundation

/// Opt-in counters shared by the renderers in a process. Sample switches once
/// so a frame never observes a different pipeline policy halfway through.
final class RenderFrameProfile: @unchecked Sendable {
    static let shared = RenderFrameProfile(ProcessInfo.processInfo.environment)
    let pinned: Bool?
    let reportPins: Bool
    let reportPack: Bool
    private let lock = NSLock()
    private var frame: UInt64 = 0
    private var whole: UInt64 = 0
    private var split: UInt64 = 0
    private var glyphs = GlyphPackStats()

    init(_ environment: [String: String]) {
        switch environment["RUNE_PINNED"] {
        case "all": pinned = true
        case "off": pinned = false
        default: pinned = nil
        }
        reportPins = environment["RUNE_PINNED"] != nil
        reportPack = environment["RUNE_GLYPH_PACK_STATS"] != nil
    }

    func record(split count: UInt64, whole unsplit: UInt64) {
        guard reportPins else { return }
        lock.withLock {
            split &+= count
            whole &+= unsplit
        }
    }

    func merge(_ local: GlyphPackStats) {
        guard reportPack else { return }
        lock.withLock { glyphs.merge(local) }
    }

    /// Called at frame preparation, before recording that frame's draws.
    func takeReports() -> [String] {
        guard reportPins || reportPack else { return [] }
        return lock.withLock {
            defer { frame &+= 1 }
            guard frame.isMultiple(of: 60) else { return [] }
            var reports: [String] = []
            if reportPins {
                reports.append("rune-pinned: \(split) instances split into runs, \(whole) drawn unsplit (frame \(frame))")
                split = 0
                whole = 0
            }
            if reportPack {
                if glyphs.emittedDraws > 0 || glyphs.actualUploadSpans > 0 {
                    reports.append("rune-glyph-pack (frame \(frame)): \(glyphs.formatSummary())")
                }
                glyphs = GlyphPackStats()
            }
            return reports
        }
    }
}

/// Flush the process frame-profile counters at the regular sixty-frame cadence.
/// The built-in renderers call this automatically at frame preparation.
public func reportPinned() {
    for report in RenderFrameProfile.shared.takeReports() { RuneStandardIO.error(report + "\n") }
}
