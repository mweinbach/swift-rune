import Rune

/// Two levels of settled top-level blocks. The final block always remains open to edits.
/// A prefix append keeps whole leaves and groups and summarizes only the changed suffix.
internal struct MarkdownChunkIndex: Sendable {
    static let leafSize = 32
    static let groupSize = 32
    static let groupBlocks = leafSize * groupSize

    struct Summary: Sendable, Equatable {
        var content = MarkdownDigest128(lo: 0, hi: 0)
        var sources = MarkdownDigest128(lo: 0, hi: 0)
        var tasks = MarkdownDigest128(lo: 0, hi: 0)
        var flags: UInt8 = 0
        var openSource = false
        var mathFence = false
        var task = false
        var link = false
        var deepTail = false
        var endsHeading = false
        var firstDir: MarkdownDirection?
        var lastDir: MarkdownDirection?
        var sourceCount = 0
        var diffCount = 0
        var taskCount = 0
        var sourceEnd = 0
        var taskEnd = 0

        fileprivate mutating func include(
            _ flags: UInt8, _ first: MarkdownDirection?, _ last: MarkdownDirection?,
            _ sources: Int, _ diffs: Int, _ tasks: Int
        ) {
            self.flags |= flags
            firstDir = firstDir ?? first
            lastDir = last ?? lastDir
            sourceCount += sources
            diffCount += diffs
            taskCount += tasks
        }
    }

    private(set) var leaves: [Summary] = []
    private(set) var groups: [Summary] = []

    var heapBytes: Int { MarkdownCacheBytes.array(leaves) + MarkdownCacheBytes.array(groups) }

    mutating func trimSlack() {
        MarkdownCacheBytes.trimSlack(&leaves)
        MarkdownCacheBytes.trimSlack(&groups)
    }

    mutating func sync(validBlocks: Int, doc: MarkdownParsedDoc, meta: [MarkdownPreBlock]) {
        let settled = max(0, min(doc.blocks.count, meta.count) - 1)
        let keep = min(leaves.count, max(0, min(validBlocks, settled)) / Self.leafSize)
        if keep < leaves.count { leaves.removeLast(leaves.count - keep) }
        let keepGroups = min(groups.count, keep / Self.groupSize)
        if keepGroups < groups.count { groups.removeLast(groups.count - keepGroups) }

        let targetLeaves = settled / Self.leafSize
        while leaves.count < targetLeaves {
            let start = leaves.count * Self.leafSize
            let range = start..<(start + Self.leafSize)
            let sourceStart = leaves.last?.sourceEnd ?? 0
            let taskStart = leaves.last?.taskEnd ?? 0
            leaves.append(Self.leaf(range, doc: doc, meta: meta, sourceStart: sourceStart, taskStart: taskStart))
        }
        let targetGroups = targetLeaves / Self.groupSize
        while groups.count < targetGroups {
            let start = groups.count * Self.groupSize
            groups.append(Self.group(leaves[start..<(start + Self.groupSize)]))
        }
    }

    func rootDirection(_ meta: [MarkdownPreBlock]) -> MarkdownDirection? {
        for group in groups { if let d = group.firstDir { return d } }
        for leaf in leaves.dropFirst(groups.count * Self.groupSize) { if let d = leaf.firstDir { return d } }
        for block in meta.dropFirst(leaves.count * Self.leafSize) { if let d = block.dir { return d } }
        return nil
    }

    private static func leaf(
        _ range: Range<Int>, doc: MarkdownParsedDoc, meta: [MarkdownPreBlock], sourceStart: Int, taskStart: Int
    ) -> Summary {
        var summary = Summary()
        var content = MarkdownPairHasher()
        for i in range {
            let block = meta[i]
            content.writeDigest(block.digest)
            summary.include(block.flags, block.dir, block.dir, Int(block.srcN), Int(block.diffN), Int(block.taskN))
            if !block.links.isEmpty { summary.link = true }
            if i < doc.maps.count, case .deepTail = doc.maps[i] { summary.deepTail = true }
        }
        if case .heading = doc.blocks[range.upperBound - 1] { summary.endsHeading = true }
        summary.content = content.finish128()

        summary.sourceEnd = sourceStart + summary.sourceCount
        summary.taskEnd = taskStart + summary.taskCount
        guard summary.sourceEnd <= doc.sources.count, summary.taskEnd <= doc.tasks.count else {
            // A stale cursor must force the ordinary per-block path.
            summary.openSource = true
            return summary
        }
        if summary.sourceCount > 0 {
            var h = MarkdownPairHasher()
            for source in doc.sources[sourceStart..<summary.sourceEnd] {
                if source.open { summary.openSource = true }
                if KitMath.isMathFence(source.language) { summary.mathFence = true }
                h.writeOptionalString(source.language)
                h.writeInt(source.length)
                h.writeInt(source.colouredBytes)
                h.writeBool(source.open)
            }
            summary.sources = h.finish128()
        }
        if summary.taskCount > 0 {
            var h = MarkdownPairHasher()
            for task in doc.tasks[taskStart..<summary.taskEnd] {
                h.writeBool(task != nil)
                if let task {
                    summary.task = true
                    h.writeByte(task.state.rawValue)
                    h.writeInt(task.markerOffset)
                }
            }
            summary.tasks = h.finish128()
        }
        return summary
    }

    private static func group(_ children: ArraySlice<Summary>) -> Summary {
        var summary = Summary()
        var content = MarkdownPairHasher()
        var sources = MarkdownPairHasher()
        var tasks = MarkdownPairHasher()
        for leaf in children {
            content.writeDigest(leaf.content)
            summary.include(leaf.flags, leaf.firstDir, leaf.lastDir, leaf.sourceCount, leaf.diffCount, leaf.taskCount)
            summary.openSource = summary.openSource || leaf.openSource
            summary.mathFence = summary.mathFence || leaf.mathFence
            summary.link = summary.link || leaf.link
            summary.task = summary.task || leaf.task
            summary.deepTail = summary.deepTail || leaf.deepTail
            summary.endsHeading = leaf.endsHeading
            summary.sourceEnd = leaf.sourceEnd
            summary.taskEnd = leaf.taskEnd
            sources.writeInt(leaf.sourceCount)
            sources.writeDigest(leaf.sources)
            tasks.writeInt(leaf.taskCount)
            tasks.writeDigest(leaf.tasks)
        }
        summary.content = content.finish128()
        if summary.sourceCount > 0 { summary.sources = sources.finish128() }
        if summary.taskCount > 0 { summary.tasks = tasks.finish128() }
        return summary
    }
}
