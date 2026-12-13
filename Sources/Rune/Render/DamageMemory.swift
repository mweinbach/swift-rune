import RunePerf

/// CPU allocations kept alive between paints by retained rendering. Target
/// textures are counted separately in the device residency report.
struct DamageMemory: Sendable {
    private static let gauge = MemoryGauge.heap("rune.render.damage")
    private var lease = MemoryLease.empty(gauge: Self.gauge)
    var bytes: Int { Int(clamping: lease.bytes) }

    mutating func set(_ bytes: Int) {
        if !isKnownUniquelyReferenced(&lease) { lease = .empty(gauge: Self.gauge) }
        lease.set(Int64(clamping: bytes))
    }

    static func bytes<Element>(_ values: [Element]) -> Int {
        values.capacity * MemoryLayout<Element>.stride
    }

    static func runsBytes(_ rows: [[Range<Int>]]) -> Int {
        rows.reduce(bytes(rows)) { $0 + bytes($1) }
    }

    static func needsTrim<Element>(_ values: [Element], floor: Int) -> Bool {
        if values.isEmpty { return values.capacity > 0 }
        return values.capacity > 2 * max(values.count, floor)
    }

    /// Retain a warm floor for small live buffers. Don't resize for minor
    /// fluctuations or hold peak capacity once a vector is no longer used.
    static func trim<Element>(_ values: inout [Element], floor: Int) {
        guard needsTrim(values, floor: floor) else { return }
        if values.isEmpty { values = []; return }
        var result: [Element] = []
        result.reserveCapacity(max(values.count, floor))
        result.append(contentsOf: values)
        values = result
    }
}

extension FrameDamageScratch {
    var storageBytes: Int {
        var result = DamageMemory.bytes(oldHashes) + DamageMemory.bytes(newHashes)
        result += counts.capacity * MemoryLayout<(UInt64, Int32, Int)>.stride
        result += DamageMemory.bytes(each) + DamageMemory.bytes(oldLayers) + DamageMemory.bytes(newLayers)
        result += DamageMemory.bytes(clipStack) + DamageMemory.bytes(diffs)
        result += DamageMemory.bytes(fastOld) + DamageMemory.bytes(fastNew)
        result += DamageMemory.bytes(symPairs) + DamageMemory.bytes(symHoles)
        result += DamageMemory.bytes(suffixOccluders) + DamageMemory.bytes(subtraction)
        return result
    }

    mutating func trimUnused() {
        DamageMemory.trim(&oldHashes, floor: 1024)
        DamageMemory.trim(&newHashes, floor: 1024)
        if counts.isEmpty || counts.capacity > 2 * max(1024, counts.count) {
            // Counts are filled anew on every multiset comparison.
            counts = [:]
        }
        DamageMemory.trim(&each, floor: 1024)
        DamageMemory.trim(&oldLayers, floor: 16)
        DamageMemory.trim(&newLayers, floor: 16)
        DamageMemory.trim(&clipStack, floor: 16)
        DamageMemory.trim(&diffs, floor: 64)
        DamageMemory.trim(&symPairs, floor: FrameDamage.maxRects)
        DamageMemory.trim(&symHoles, floor: FrameDamage.maxRects)
        DamageMemory.trim(&fastOld, floor: 64)
        DamageMemory.trim(&fastNew, floor: 64)
        DamageMemory.trim(&suffixOccluders, floor: 16)
        DamageMemory.trim(&subtraction, floor: 16)
    }
}
