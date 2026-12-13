import RuneMotion

/// Input, paint, sticky headers and reports must agree on the whole
/// subtree, even when only its parent has entered the exiting phase.
struct ExitMask: Sendable {
    private var generation: UInt64?
    private var roots: [NodeId] = []
    private var flags = PaintBits()
    #if DEBUG
    private(set) var builds = 0
    #endif

    mutating func forget() {
        guard generation != nil else { return }
        generation = nil
        roots = []
    }

    var heapBytes: Int { flags.heapBytes + PaintKeep.bytes(roots) }

    mutating func trim(liveNodes: Int) {
        if generation == nil { flags.reset() }
        flags.trim(minimumBits: max(64, 2 * liveNodes))
        PaintKeep.shrinkArray(&roots, maxCapacity: 16)
    }

    func matches(count: Int, generation: UInt64, exiting: [NodeId]) -> Bool {
        self.generation == generation && flags.count == count && roots == exiting
    }

    subscript(index: Int) -> Bool {
        flags.indices.contains(index) && flags[index]
    }

    mutating func rebuild<State>(
        nodes: [Runtime<State>.FlatNode], byID: [NodeId: Int], generation: UInt64, exiting: [NodeId]
    ) {
        self.generation = generation
        roots = exiting
        flags.reset(count: nodes.count)
        #if DEBUG
        builds += 1
        #endif
        // Swift can retain exits in a snapshot outside the mounted tree.
        // In that case none of the current nodes inherit the exit.
        var first = nodes.endIndex
        for id in exiting {
            guard let i = byID[id], nodes.indices.contains(i), nodes[i].nodeId == id else { continue }
            flags[i] = true
            first = min(first, i)
        }
        for i in first..<nodes.endIndex {
            if let parent = nodes[i].ancestorIndex, parent < i, flags[parent] {
                flags[i] = true
            }
        }
    }
}

/// Per-runtime scratch, independent of the retained command buffers. The
/// reference and native walks both publish their dissolve state here.
final class PaintMasks {
    var exits = ExitMask()
    var dissolve = PaintBits()
}

extension Runtime {
    /// The scene can change between paint and input without committing a
    /// layout. The exact list of exiting roots is part of the cache key.
    internal func subtreeExiting(_ index: Int) -> Bool {
        let exiting = scene.exiting
        guard !exiting.isEmpty else {
            paintMasks.exits.forget()
            return false
        }
        guard flatNodes.indices.contains(index) else { return false }
        if !paintMasks.exits.matches(count: flatNodes.count, generation: layoutCommitGen, exiting: exiting) {
            paintMasks.exits.rebuild(nodes: flatNodes, byID: nodeIndexById, generation: layoutCommitGen, exiting: exiting)
        }
        return paintMasks.exits[index]
    }
}
