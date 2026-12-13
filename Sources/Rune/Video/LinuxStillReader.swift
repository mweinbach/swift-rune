#if os(Linux) && canImport(CRuneMedia)
import CRuneMedia
import Foundation

/// A bounded two-picture window over a paused appsink. Reading sequential
/// timestamps retains their original PTS and avoids repeated exact seeks,
/// which GStreamer can round to the requested segment start.
internal struct LinuxStillReader {
    struct Picture {
        let frame: ByteFrame
        let pts: Double
    }

    private var current: Picture?
    private var next: Picture?
    private var opened = false
    var shownTime: Double? { current?.pts }

    static func pull(_ handle: OpaquePointer, at time: Double?) throws -> Picture? {
        var delivery = LinuxVideoCaps.Delivery()
        var error = [CChar](repeating: 0, count: 512)
        let result = delivery.pull(handle, time: time, error: &error)
        if let failure = delivery.failure { throw failure }
        guard result >= 0 else { throw DesktopMediaDecoder.failure(error) }
        guard let frame = delivery.frame else { return nil }
        let pts = rune_media_last_picture_time(handle)
        return Picture(frame: frame, pts: pts.isFinite && pts >= 0 ? pts : time ?? 0)
    }

    private static func scan(_ handle: OpaquePointer, active: Bool) throws {
        var error = [CChar](repeating: 0, count: 512)
        let size = error.count
        guard rune_gst_scan(handle, active ? 1 : 0, &error, size) != 0 else {
            throw DesktopMediaDecoder.failure(error)
        }
    }

    mutating func frame(_ handle: OpaquePointer, at seconds: Double) throws -> ByteFrame? {
        let target = seconds.isFinite ? max(0, seconds) : 0
        if !opened {
            current = try Self.pull(handle, at: nil)
            opened = true
        }
        let cutoff = target + 0.000_001
        let contiguous = current.map { $0.pts <= cutoff && target - $0.pts < 1 } ?? false
        if !contiguous {
            current = nil
            next = nil
            // An accurate seek clips the PTS of the first returned sample.
            // Start at the preceding keyframe and walk forward so a backward
            // step still exposes the actual presentation timestamp.
            var error = [CChar](repeating: 0, count: 512)
            let size = error.count
            // Some demuxers quantize the seek to a container tick before
            // applying SNAP_BEFORE. If that rounded up across a boundary,
            // start one second earlier and scan to the original target.
            for anchor in [target, max(0, target - 1)] {
                if rune_gst_seek_before(handle, anchor, &error, size) != 0,
                   let frame = try Self.pull(handle, at: nil) {
                    current = frame
                    if frame.pts <= cutoff || anchor == 0 { break }
                }
                if anchor == 0 { break }
            }
            if current == nil { current = try Self.pull(handle, at: target) }
        }
        if let next {
            if next.pts > cutoff { return current?.frame }
            current = next
            self.next = nil
        }
        guard let initial = current, initial.pts <= cutoff else { return current?.frame }
        if initial.pts == target { return initial.frame }
        try Self.scan(handle, active: true)
        var scanned = 0
        do {
            for _ in 0..<512 {
                guard let candidate = try Self.pull(handle, at: nil) else { break }
                if candidate.pts > cutoff {
                    next = candidate
                    break
                }
                current = candidate
                scanned += 1
            }
        } catch {
            try? Self.scan(handle, active: false)
            throw error
        }
        try Self.scan(handle, active: false)
        if scanned == 512 && next == nil {
            // Very long GOPs stay bounded without returning a stale frame.
            current = try Self.pull(handle, at: target)
        }
        return current?.frame
    }
}
#endif
