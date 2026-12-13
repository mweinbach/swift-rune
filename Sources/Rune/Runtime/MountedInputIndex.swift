/// Candidate indices are sorted in preorder. A stale index (including a
/// partially installed tree) falls back to the complete range without
/// allocating an array or assuming indices from the prior tree are valid.
struct MountedInputCandidates: RandomAccessCollection {
    let stored: [Int]?
    let endIndex: Int
    var startIndex: Int { 0 }

    @inline(__always)
    subscript(position: Int) -> Int { stored?[position] ?? position }
}

/// Index only authored handlers. Visibility, modal membership, press origin
/// and keyboard ownership are checked by the dispatcher at event time.
struct MountedInputIndex {
    private(set) var menuKeys: [Int] = []
    private(set) var keyLayers: [Int] = []
    private(set) var keyUps: [Int] = []
    private(set) var defaultButtons: [Int] = []
    private(set) var escape: [Int] = []
    private(set) var anyPress: [Int] = []
    private(set) var physical: [Int] = []
    private(set) var secureNodes: [Int] = []
    private(set) var carried = 0
    private var generation: UInt64 = 0
    private var count: Int = -1
    private var storage: UInt = 0

    mutating func trim() {
        trimMountBuffer(&menuKeys)
        trimMountBuffer(&keyLayers)
        trimMountBuffer(&keyUps)
        trimMountBuffer(&defaultButtons)
        trimMountBuffer(&escape)
        trimMountBuffer(&anyPress)
        trimMountBuffer(&physical)
        trimMountBuffer(&secureNodes)
    }

    mutating func recycle(into next: inout Self, live: Int) {
        reclaimMountBuffer(&menuKeys, &next.menuKeys, live: live)
        reclaimMountBuffer(&keyLayers, &next.keyLayers, live: live)
        reclaimMountBuffer(&keyUps, &next.keyUps, live: live)
        reclaimMountBuffer(&defaultButtons, &next.defaultButtons, live: live)
        reclaimMountBuffer(&escape, &next.escape, live: live)
        reclaimMountBuffer(&anyPress, &next.anyPress, live: live)
        reclaimMountBuffer(&physical, &next.physical, live: live)
        reclaimMountBuffer(&secureNodes, &next.secureNodes, live: live)
    }

    var retainedBytes: Int {
        (menuKeys.capacity + keyLayers.capacity + keyUps.capacity + defaultButtons.capacity
         + escape.capacity + anyPress.capacity + physical.capacity + secureNodes.capacity) * MemoryLayout<Int>.stride
    }

    mutating func refreshSecureNodes<State>(_ nodes: [Runtime<State>.FlatNode], generation: UInt64) {
        secureNodes.removeAll(keepingCapacity: true)
        for i in nodes.indices where nodes[i].isInSecureSubtree { secureNodes.append(i) }
        stamp(nodes, generation: generation)
    }

    /// Array identity is only a stamp. Its numerical value is never dereferenced.
    mutating func stamp<State>(_ nodes: [Runtime<State>.FlatNode], generation: UInt64) {
        self.generation = generation
        count = nodes.count
        storage = nodes.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
    }

    @inline(__always)
    func isFresh<State>(_ nodes: [Runtime<State>.FlatNode], generation: UInt64) -> Bool {
        if self.generation != generation || count != nodes.count { return false }
        return nodes.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) == storage }
    }

    @inline(__always)
    mutating func record<State>(_ element: borrowing El<State>, at index: Int) {
        if element.isSecure || element.inheritsSecureText { secureNodes.append(index) }
        guard element.hasAuthoredHandlers else { return }
        let isDefault = element.isDefaultButton
        element.withAuthoredHandlers { handlers in
            if !handlers.menuKeys.isEmpty { menuKeys.append(index) }
            if handlers.keyLayerUp != nil {
                keyLayers.append(index)
                keyUps.append(index)
            } else {
                if handlers.keyLayer != nil { keyLayers.append(index) }
                if handlers.onKeyUp != nil { keyUps.append(index) }
            }
            if isDefault, handlers.hasPress { defaultButtons.append(index) }
            if handlers.onEscape != nil { escape.append(index) }
            if handlers.onAnyPress != nil { anyPress.append(index) }
            if handlers.onPhysicalInput != nil { physical.append(index) }
        }
    }

    /// Spans need not be in their old order. For each sparse list, locate
    /// the start in the old coordinate space and append only that slice.
    static func carryIndices(
        _ source: [Int], range: Range<Int>, to start: Int, appendingTo destination: inout [Int]
    ) {
        guard let last = source.last, last >= range.lowerBound, source[0] < range.upperBound else { return }
        let delta = start - range.lowerBound
        var left = 0
        var right = source.count
        if source[0] < range.lowerBound {
            while left < right {
                let middle = left + (right - left) / 2
                if source[middle] < range.lowerBound { left = middle + 1 }
                else { right = middle }
            }
        }
        while left < source.count && source[left] < range.upperBound {
            destination.append(source[left] + delta)
            left += 1
        }
    }

    mutating func carry(from previous: MountedInputIndex, range: Range<Int>, to start: Int) {
        func copy(_ source: [Int], _ destination: inout [Int]) {
            Self.carryIndices(source, range: range, to: start, appendingTo: &destination)
        }
        copy(previous.menuKeys, &menuKeys)
        copy(previous.keyLayers, &keyLayers)
        copy(previous.keyUps, &keyUps)
        copy(previous.defaultButtons, &defaultButtons)
        copy(previous.escape, &escape)
        copy(previous.anyPress, &anyPress)
        copy(previous.physical, &physical)
        copy(previous.secureNodes, &secureNodes)
        carried += range.count
    }
}

extension Runtime {
    @inline(__always)
    func inputCandidates(_ path: KeyPath<MountedInputIndex, [Int]>) -> MountedInputCandidates {
        let input = layoutObservers.input
        guard input.isFresh(flatNodes, generation: layoutCommitGen) else {
            return MountedInputCandidates(stored: nil, endIndex: flatNodes.count)
        }
        let list = input[keyPath: path]
        return MountedInputCandidates(stored: list, endIndex: list.count)
    }
}
