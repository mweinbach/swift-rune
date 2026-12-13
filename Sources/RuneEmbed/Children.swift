extension TreeStore {
    func container(_ id: NodeID) throws -> RetainedNode {
        let node = try require(id)
        guard node.kind.isContainer else { throw PatchError.notAContainer(id) }
        return node
    }

    private func ancestors(of id: NodeID) -> Set<NodeID> {
        var parents: Set<NodeID> = []
        var cursor: NodeID? = id
        while let current = cursor {
            parents.insert(current)
            cursor = nodes[current]?.parent
        }
        return parents
    }

    private func checkDepth(of child: NodeID, at depth: Int) throws {
        var stack = [(child, depth)]
        while let (current, level) = stack.popLast() {
            guard level <= limits.maxDepth else {
                throw PatchError.limitExceeded(what: "tree depth", limit: limits.maxDepth)
            }
            for id in nodes[current]?.children ?? [] { stack.append((id, level + 1)) }
        }
    }

    mutating func detach(_ child: NodeID) {
        guard let node = nodes[child], let parent = node.parent else { return }
        if let i = nodes[parent]?.children.firstIndex(of: child) { nodes[parent]?.children.remove(at: i) }
        nodes[child]?.parent = nil
        bump(parent, delta: -node.inputCount)
    }

    mutating func replaceChildren(_ parent: NodeID, _ children: [NodeID]) throws -> Bool {
        let old = try container(parent).children
        guard children.count <= limits.maxChildrenPerNode else {
            throw PatchError.limitExceeded(what: "children", limit: limits.maxChildrenPerNode)
        }
        guard old != children else { return false }
        let parents = ancestors(of: parent)
        var unique: Set<NodeID> = []
        // Validate the entire operation before detaching even one child.
        for child in children {
            guard unique.insert(child).inserted else { throw PatchError.duplicateChild(parent: parent, child: child) }
            guard contains(child) else { throw PatchError.unknownNode(child) }
            guard !parents.contains(child) else { throw PatchError.cycleDetected(parent: parent, child: child) }
            try checkDepth(of: child, at: parents.count)
        }
        var delta = 0
        for child in old {
            nodes[child]?.parent = nil
            delta -= nodes[child]?.inputCount ?? 0
        }
        for child in children { detach(child) }
        for child in children {
            nodes[child]?.parent = parent
            delta += nodes[child]?.inputCount ?? 0
        }
        nodes[parent]?.children = children
        bump(parent, delta: delta)
        return true
    }

    mutating func insert(parent: NodeID, child: NodeID, index: Int?) throws -> Bool {
        let length = try container(parent).children.count
        let node = try require(child)
        let parents = ancestors(of: parent)
        guard !parents.contains(child) else { throw PatchError.cycleDetected(parent: parent, child: child) }
        let position = index ?? length
        guard (0...length).contains(position) else {
            throw PatchError.indexOutOfBounds(parent: parent, index: position, len: length)
        }
        if node.parent == parent { return try move(parent: parent, child: child, index: min(length - 1, position)) }
        guard length < limits.maxChildrenPerNode else {
            throw PatchError.limitExceeded(what: "children", limit: limits.maxChildrenPerNode)
        }
        try checkDepth(of: child, at: parents.count)
        detach(child)
        nodes[parent]?.children.insert(child, at: position)
        nodes[child]?.parent = parent
        bump(parent, delta: node.inputCount)
        return true
    }

    mutating func move(parent: NodeID, child: NodeID, index: Int) throws -> Bool {
        let length = try container(parent).children.count
        guard (0..<length).contains(index) else {
            throw PatchError.indexOutOfBounds(parent: parent, index: index, len: length)
        }
        guard let old = nodes[parent]?.children.firstIndex(of: child) else {
            throw PatchError.childNotFound(parent: parent, child: child)
        }
        guard index != old else { return false }
        nodes[parent]?.children.remove(at: old)
        nodes[parent]?.children.insert(child, at: index)
        bump(parent)
        return true
    }
}
