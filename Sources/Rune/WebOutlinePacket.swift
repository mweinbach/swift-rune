import Foundation

/// A browser canvas negotiates direct outline support independently of atlas
/// masks. Explicit smoothing and moving glyphs may request the pipeline. The
/// classic pipeline keeps drawing until the driver reports a successful link.
final class WebOutlineSupport {
    enum Pipeline: Int32 { case unsupported = -1, cold, ready }
    private(set) var pipeline = Pipeline.unsupported
    private var requested = false
    private var direct = false

    @discardableResult
    func configure(_ status: Pipeline) -> Bool {
        pipeline = status
        if status != .cold { requested = false }
        return requested
    }

    func supports(_ lcd: Bool) -> (outlines: Bool, lcd: Bool) {
        if pipeline == .cold { requested = true }
        // Neither browser backend offers dual-source blending.
        return (pipeline == .ready, false)
    }

    /// Do not share a glyph store across in-canvas children or an isolated
    /// capture. An atlas-only frame cannot reuse the previous direct stream.
    func switching(_ eligible: Bool) -> Bool {
        let next = eligible && pipeline == .ready
        defer { direct = next }
        return next != direct
    }
}

/// The persistent outline texture is append-only within a generation. Store
/// identity is also required because separate canvases can use identical local
/// generation counters. A failed or forced draw always replays the full prefix.
struct WebOutlinePacket {
    struct Resident: Equatable {
        let id: UUID
        let generation: UInt64
        let used: Int

        init(_ snapshot: RenderOutlineAtlas) {
            id = snapshot.storeID
            generation = snapshot.generation
            used = snapshot.usedTexels
        }
    }

    let resident: Resident
    let first: Int
    private let base: Int
    private let values: [SIMD4<UInt32>]
    var byteCount: Int { 32 + (resident.used - first) * 16 }

    init?(_ snapshot: RenderOutlineAtlas, previous: Resident?) {
        let current = Resident(snapshot)
        guard snapshot.payload.base >= 0, current.used > 0, current.used <= Int(OutlineStore.width * OutlineStore.maxRows) else { return nil }
        let prior = previous.flatMap { prior in
            prior.id == current.id && prior.generation == current.generation && prior.used >= 0 && prior.used <= current.used
                ? prior.used : nil
        } ?? 0
        guard let upload = snapshot.payload.uploadData(after: prior),
              upload.base >= 0, upload.base <= prior, current.used - upload.base <= upload.values.count else { return nil }
        resident = current
        first = prior
        base = upload.base
        values = upload.values
    }

    func append(to append: (UnsafeRawBufferPointer) -> Void) {
        withUnsafeBytes(of: resident.id.uuid, append)
        withUnsafeBytes(of: resident.generation.littleEndian, append)
        withUnsafeBytes(of: SIMD2(UInt32(first).littleEndian, UInt32(resident.used).littleEndian), append)
        guard first < resident.used else { return }
        values.withUnsafeBytes { bytes in
            let range = (first - base) * 16..<(resident.used - base) * 16
            append(UnsafeRawBufferPointer(rebasing: bytes[range]))
        }
    }
}
