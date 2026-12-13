import Foundation

/// Byte-backed and DOM video surfaces appended after the atlases in a browser RenderFrame packet.
/// Repeated placements share one upload. Retaining the previous surface also keeps
/// its object-identity key unique while the browser still references its textures.
struct WebSurfacePacket {
    typealias Participant = (surface: NativeSurface, frameID: UInt64)

    fileprivate struct Resident {
        let surface: NativeSurface
        let revision: UInt64
        let id: UInt64
        let size: (UInt32, UInt32)
        let format: SurfacePixelFormat
        let byteBacked: Bool
    }

    struct Cache {
        fileprivate var residents: [UInt: Resident] = [:]
        fileprivate var participants: [Participant] = []

        mutating func takeParticipants() -> [Participant] {
            defer { participants = [] }
            return participants
        }
    }

    /// The Web backends have one serially submitted texture per source. They
    /// can patch the last acknowledged revision directly. Limit both region
    /// count and area before copying anything across the WASM boundary.
    private struct Patch {
        let previous: UInt64
        var rects: [SIMD4<UInt32>] = []
        var firstLength = 0
        var secondLength = 0

        init?(_ frame: NativeSurfaceVideoFrame, _ old: Resident?) {
            guard let old, old.byteBacked, frame.size == old.size, frame.format == old.format,
                  frame.id != old.id, frame.byteDelta?.predecessorFrameId == old.id,
                  let dirty = frame.byteDelta?.dirtyRects, dirty.count <= 64 else { return nil }
            previous = old.revision
            let full = UInt64(frame.size.0) * UInt64(frame.size.1)
            var pixels: UInt64 = 0
            for rect in dirty {
                guard let q = ByteFrameDelta.clamp(rect, width: frame.size.0, height: frame.size.1,
                                                   biplanar: frame.format.isBiplanar) else { continue }
                let area = UInt64(q.z) * UInt64(q.w)
                guard area < full - full / 4 - pixels else { return nil }
                pixels += area
                rects.append(q)
            }
            let bpp = frame.format.rowBytesPerPixel
            guard pixels <= UInt64(Int.max / bpp) else { return nil }
            firstLength = Int(pixels) * bpp
            secondLength = frame.format.isBiplanar ? firstLength / 2 : 0
        }

        func append(to packet: inout Data, planes: [Data], width: Int, stride: Int) {
            let header: [UInt32] = [UInt32(truncatingIfNeeded: previous), UInt32(previous >> 32), UInt32(rects.count)]
            header.withUnsafeBytes { packet.append(contentsOf: $0) }
            rects.withUnsafeBytes { packet.append(contentsOf: $0) }
            let row = width * stride
            for (index, plane) in planes.enumerated() {
                plane.withUnsafeBytes { bytes in
                    for rect in rects {
                        let count = Int(rect.z) * stride
                        var start = (Int(rect.y) >> index) * row + Int(rect.x) * stride
                        for _ in 0..<(Int(rect.w) >> index) {
                            packet.append(contentsOf: bytes[start..<(start + count)])
                            start += row
                        }
                    }
                }
            }
        }
    }

    let bytes: Data
    let count: Int
    let next: Cache

    init(_ surfaces: [SurfaceDraw], srgbBlend: Bool, size: SIMD2<UInt32>, previous: Cache = .init()) throws {
        var data = Data()
        var count = 0
        var cache = Cache()
        typealias Snapshot = (frame: NativeSurfaceVideoFrame, mirrored: Bool, revision: UInt64)
        var snapshots: [UInt: Snapshot] = [:]
        for draw in surfaces where draw.rect.z > 0 && draw.rect.w > 0 {
            let key = draw.surface.key
            guard let snapshot = snapshots[key] ?? draw.surface.renderSnapshot() else { continue }
            snapshots[key] = snapshot
            let frame = snapshot.frame
            let planes: [Data]
            let videoElement: UInt32
            var external: UInt32 = 0, uploadOptions: UInt32 = 0
            switch frame.source {
            case .bytes(let image):
                planes = image.planes
                videoElement = 0
            #if os(WASI)
            case .webVideo(let video):
                planes = []
                videoElement = video.elementID
            case .webExternal(let image):
                planes = []
                videoElement = 0
                external = image.externalID
                uploadOptions = (image.flipY ? 1 : 0) | (image.premultipliedAlpha ? 2 : 0)
            #endif
            default:
                throw NativeSurfaceError.importFailed("browser requires byte-backed or DOM video surfaces")
            }
            let old = cache.residents[key] ?? previous.residents[key]
            let sendPlanes = old?.revision != snapshot.revision && !planes.isEmpty
            let patch = sendPlanes ? Patch(frame, old) : nil
            let firstSize = patch?.firstLength ?? (sendPlanes ? planes[0].count : 0)
            let secondSize = patch?.secondLength ?? (sendPlanes && planes.count == 2 ? planes[1].count : 0)
            // SDR records remain 248 bytes. Bit 31 adds four HDR constants.
            // Bit 30 replaces the first byte count with a DOM video ID.
            // Bit 29 uses both counts for an external object ID and upload options.
            let hasHDR = frame.color.transfer.isHDR
            let tag: UInt32 = external != 0 ? 0x2000_0000 : (videoElement != 0 ? 0x4000_0000 : 0)
            // Bit 28 adds a predecessor revision and up to 64 damage rectangles.
            // Byte counts then cover tightly packed changed rows in each plane.
            let patchTag: UInt32 = patch == nil ? 0 : 0x1000_0000
            let format = frame.format.rawValue | (hasHDR ? 0x8000_0000 : 0) | tag | patchTag
            let recordBytes = (hasHDR ? 264 : 248) + (patch.map { 12 + 16 * $0.rects.count } ?? 0)
            guard let firstLength = UInt32(exactly: firstSize), let secondLength = UInt32(exactly: secondSize),
                  data.count <= Int.max - recordBytes,
                  firstSize <= Int.max - data.count - recordBytes,
                  secondSize <= Int.max - data.count - recordBytes - firstSize else {
                throw NativeSurfaceError.importFailed("WebGL surface packet exceeds addressable memory")
            }
            let header: [UInt32] = [
                draw.beforeInstance, UInt32(truncatingIfNeeded: key), UInt32(UInt64(key) >> 32),
                UInt32(truncatingIfNeeded: snapshot.revision), UInt32(snapshot.revision >> 32),
                frame.size.0, frame.size.1, format,
                external != 0 ? external : (videoElement == 0 ? firstLength : videoElement),
                external != 0 ? uploadOptions : secondLength
            ]
            header.withUnsafeBytes { data.append(contentsOf: $0) }
            let uniforms = draw.glUniforms(frame: frame, mirrored: snapshot.mirrored, srgbBlend: srgbBlend,
                                          width: Int(size.x), height: Int(size.y))
            uniforms.withUnsafeBytes { data.append(contentsOf: $0) }
            if hasHDR {
                let hdr = SurfaceHDR.uniform(transfer: frame.color.transfer, peakNits: frame.hdrPeakNits, headroom: 1)
                withUnsafeBytes(of: hdr) { data.append(contentsOf: $0) }
            }
            if let patch {
                patch.append(to: &data, planes: planes, width: Int(frame.size.0), stride: frame.format.rowBytesPerPixel)
            } else if sendPlanes {
                for plane in planes { data.append(plane) }
            }
            cache.residents[key] = Resident(surface: draw.surface, revision: snapshot.revision, id: frame.id,
                                            size: frame.size, format: frame.format, byteBacked: !planes.isEmpty)
            cache.participants.append((draw.surface, frame.id))
            count += 1
        }
        self.bytes = data
        self.count = count
        self.next = cache
    }
}

/// Keeps the exact submitted frames alive until the browser signals their GL fence.
/// Per-placement timing follows the Metal and desktop GL surface lifecycle.
final class WebSurfaceTimings {
    private var next: UInt32 = 0
    private var pending: [UInt32: (at: ContinuousClock.Instant, frames: [WebSurfacePacket.Participant])] = [:]

    func submit(_ frames: [WebSurfacePacket.Participant]) -> UInt32 {
        guard !frames.isEmpty else { return 0 }
        repeat { next &+= 1 } while next == 0 || pending[next] != nil
        let token = next
        let now = ContinuousClock.now
        pending[token] = (now, frames)
        for item in frames { item.surface.report(FrameTiming(frameId: item.frameID, submittedAt: now)) }
        return token
    }

    func complete(_ token: UInt32, success: Bool) {
        guard let submission = pending.removeValue(forKey: token), success else { return }
        let now = ContinuousClock.now
        for item in submission.frames {
            item.surface.report(FrameTiming(frameId: item.frameID, submittedAt: submission.at, completedAt: now))
        }
    }
}

#if os(WASI)
extension RuneWebReactor {
    static let surfaceTimings = WebSurfaceTimings()
}

@MainActor @_cdecl("rune_web_surface_submission")
func runeWebSurfaceSubmission() -> UInt32 {
    let frames = RuneWebReactor.surfaceCache.takeParticipants()
    return RuneWebReactor.surfaceTimings.submit(frames)
}

@MainActor @_cdecl("rune_web_surface_complete")
func runeWebSurfaceComplete(_ token: UInt32, _ success: Int32) {
    RuneWebReactor.surfaceTimings.complete(token, success: success != 0)
}
#endif
