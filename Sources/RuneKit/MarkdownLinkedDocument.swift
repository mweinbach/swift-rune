import Foundation
import Rune

/// A generation belongs to a parsed document, including its absolute byte
/// offsets. A splice gets a fresh generation even when all labels are equal.
internal final class MarkdownDocumentGeneration: Sendable {}

internal final class MarkdownLinkCache: @unchecked Sendable {
    struct Key: Hashable, Sendable {
        let content: MarkdownDigest128
        let policy: MarkdownDigest128
    }

    /// An unchanged result needs only the weak generation. Retaining its
    /// input buffers here would force a copy on the next streaming append.
    enum Result {
        case unchanged
        case changed([MarkdownDocBlock], [MarkdownBlockMap], [MarkdownPreBlock], MarkdownChunkIndex)

        func applying(to doc: MarkdownParsedDoc, meta: [MarkdownPreBlock], chunks: MarkdownChunkIndex)
            -> MarkdownTextLinks.Document {
            switch self {
            case .unchanged:
                return (doc, meta, chunks)
            case .changed(let blocks, let maps, let updated, let linked):
                var output = doc
                output.blocks = blocks
                output.maps = maps
                return (output, updated, linked)
            }
        }
    }

    private struct Recent {
        weak var generation: MarkdownDocumentGeneration?
        let policy: MarkdownDigest128
        let result: Result
    }

    private let lock = NSLock()
    private var recent: [Recent] = []
    fileprivate let blocks = BudgetCache<Key, MarkdownTextLinks.BlockResult>(limitBytes: 2 << 20, gauge: MarkdownDocCache.gauge)
    fileprivate let rows = BudgetCache<Key, MarkdownTextLinks.RowResult>(limitBytes: 1 << 20, gauge: MarkdownDocCache.gauge)

    static var shared: MarkdownLinkCache {
        runeExecutionLocal(forKey: "rune.kit.markdown.textLinks", create: MarkdownLinkCache.init)
    }

    var recentCount: Int { lock.withLock { recent.count } }
    var recentCapacity: Int { lock.withLock { recent.capacity } }
    private static let limit = 4

    init() {
        registerThreadRestHook { [weak self] in self?.rest() }
        registerThreadTrimHook { [weak self] in self?.trim() }
    }

    func rest() {
        blocks.rest()
        rows.rest()
        lock.withLock { recent.removeAll() }
    }

    func trim() {
        blocks.trimUnused()
        rows.trimUnused()
        lock.withLock {
            recent.removeAll { $0.generation == nil }
            if recent.isEmpty { recent = [] }
            else if recent.capacity > Self.limit { MarkdownCacheBytes.trimSlack(&recent) }
        }
    }

    func get(_ generation: MarkdownDocumentGeneration, policy: MarkdownDigest128) -> Result? {
        lock.withLock {
            guard let i = recent.firstIndex(where: { $0.generation === generation && $0.policy == policy }) else {
                return nil
            }
            if i > 0 { recent.insert(recent.remove(at: i), at: 0) }
            return recent[0].result
        }
    }

    func save(_ generation: MarkdownDocumentGeneration, policy: MarkdownDigest128, result: Result) {
        lock.withLock {
            recent.removeAll { $0.generation == nil || ($0.generation === generation && $0.policy == policy) }
            if recent.count >= Self.limit { recent.removeLast() }
            recent.insert(.init(generation: generation, policy: policy, result: result), at: 0)
        }
    }
}

extension MarkdownTextLinks {
    typealias Document = (doc: MarkdownParsedDoc, meta: [MarkdownPreBlock], chunks: MarkdownChunkIndex)

    /// A block can be shared at different source offsets. Its edit plan only
    /// records output positions, in the same cell order as mappingSpans.
    fileprivate struct Plan: Sendable {
        struct Slot: Sendable {
            let index: Int
            let edits: [Edit]
        }
        var count = 0
        var slots: [Slot] = []

        mutating func append(_ edits: [Edit]) {
            if !edits.isEmpty { slots.append(.init(index: count, edits: edits)) }
            count += 1
        }

        mutating func append(_ plan: Plan) {
            for slot in plan.slots { slots.append(.init(index: count + slot.index, edits: slot.edits)) }
            count += plan.count
        }

        func remap(_ value: MarkdownBlockMap) -> MarkdownBlockMap {
            guard !slots.isEmpty else { return value }
            var index = 0
            var next = 0
            return value.mappingSpans { span in
                defer { index += 1 }
                guard next < slots.count, index == slots[next].index else { return span }
                defer { next += 1 }
                return MarkdownTextLinks.remap(span, slots[next].edits)
            }
        }

        var bytes: Int {
            var cost = MarkdownCacheBytes.array(slots)
            for slot in slots { cost += MarkdownCacheBytes.array(slot.edits) }
            return cost
        }
    }

    fileprivate struct BlockResult: Sendable {
        var replacement: (MarkdownDocBlock, MarkdownPreBlock)?
        let plan: Plan
        var bytes: Int {
            var cost = MemoryLayout<Self>.stride + plan.bytes + 64
            if let (block, metadata) = replacement { cost += MarkdownCacheBytes.block(block) + metadata.heapBytes() }
            return cost
        }
    }

    fileprivate struct RowResult: Sendable {
        var replacement: ([MarkdownInline], MarkdownPreRow)?
        let plan: Plan
        var bytes: Int {
            var cost = MemoryLayout<Self>.stride + plan.bytes + 64
            if let (cells, metadata) = replacement { cost += MarkdownCacheBytes.inlines(cells) + metadata.heapBytes() }
            return cost
        }
    }

    func apply(
        _ doc: MarkdownParsedDoc, _ meta: [MarkdownPreBlock], chunks: MarkdownChunkIndex,
        generation: MarkdownDocumentGeneration, cache supplied: MarkdownLinkCache? = nil
    ) -> Document {
        guard !doc.blocks.isEmpty else { return (doc, meta, chunks) }
        let cache = supplied ?? .shared
        if let result = cache.get(generation, policy: id) {
            return result.applying(to: doc, meta: meta, chunks: chunks)
        }
        var output = doc
        var updated = meta
        var validPrefix = meta.count
        for i in doc.blocks.indices where i < meta.count && i < doc.maps.count {
            let result = transform(doc.blocks[i], doc.maps[i], meta[i], cache: cache)
            if let (block, pre) = result.replacement {
                validPrefix = min(validPrefix, i)
                output.blocks[i] = block
                output.maps[i] = result.plan.remap(doc.maps[i])
                updated[i] = pre
            }
        }
        var linked = chunks
        if !chunks.leaves.isEmpty, validPrefix < meta.count {
            linked.sync(validBlocks: validPrefix, doc: output, meta: updated)
        }
        let result: MarkdownLinkCache.Result = validPrefix == meta.count
            ? .unchanged : .changed(output.blocks, output.maps, updated, linked)
        cache.save(generation, policy: id, result: result)
        return (output, updated, linked)
    }

    private func row(_ cells: [MarkdownInline], _ pre: MarkdownPreRow, cache: MarkdownLinkCache) -> RowResult {
        let key = MarkdownLinkCache.Key(content: pre.digest, policy: id)
        if let hit = cache.rows.get(key) { return hit }
        var plan = Plan()
        var linked = cells
        var changed = false
        for i in cells.indices {
            if let result = link(cells[i]) {
                linked[i] = result.inline
                plan.append(result.edits)
                changed = true
            } else {
                plan.append([])
            }
        }
        let result = RowResult(
            replacement: changed ? (linked, MarkdownMemoMeta.precomputeRow(linked)) : nil,
            plan: plan
        )
        cache.rows.insert(key, value: result, bytes: result.bytes)
        return result
    }

    private func table(
        _ original: MarkdownTableAST, _ pre: MarkdownPreTable?, cache: MarkdownLinkCache
    ) -> BlockResult {
        let headMetadata = pre?.head ?? MarkdownMemoMeta.precomputeRow(original.head)
        let head = row(original.head, headMetadata, cache: cache)
        var plan = head.plan
        var changed = false
        var value = original
        if let replacement = head.replacement {
            value.head = replacement.0
            changed = true
        }
        var rows = pre?.rows ?? []
        if rows.count > original.rows.count { rows.removeSubrange(original.rows.count...) }
        for i in original.rows.indices {
            if i == rows.count { rows.append(MarkdownMemoMeta.precomputeRow(original.rows[i])) }
            let linked = row(original.rows[i], rows[i], cache: cache)
            plan.append(linked.plan)
            if let (cells, metadata) = linked.replacement {
                value.rows[i] = cells
                rows[i] = metadata
                changed = true
            }
        }
        guard changed else { return BlockResult(plan: plan) }
        let merged = MarkdownPreTable(head: head.replacement?.1 ?? headMetadata, rows: rows)
        let metadata = MarkdownMemoMeta.tableMeta(value, previous: merged, settled: rows.count)
        return BlockResult(replacement: (.table(value), metadata), plan: plan)
    }

    private enum Step {
        case enter(MarkdownDocBlock, MarkdownBlockMap, MarkdownPreBlock)
        case quote([MarkdownDocBlock], MarkdownPreBlock)
        case item([MarkdownDocBlock], MarkdownPreItem)
        case list(UInt64?, [[MarkdownDocBlock]], MarkdownPreBlock)
    }

    private struct Branch {
        var changed = false
        var blocks: [MarkdownDocBlock]
        var meta: [MarkdownPreBlock]
        var plan = Plan()

        init(_ original: [MarkdownDocBlock], _ prior: [MarkdownPreBlock], _ children: inout [BlockResult]) {
            blocks = original
            meta = prior
            let start = children.count - blocks.count
            for i in blocks.indices {
                let child = children[start + i]
                if let (block, pre) = child.replacement {
                    changed = true
                    blocks[i] = block
                    meta[i] = pre
                }
                plan.append(child.plan)
            }
            children.removeSubrange(start...)
        }
    }

    /// Use an explicit stack to preserve the parser's nesting bounds even
    /// when the finder is enabled on a deeply nested quoted list.
    private func transform(
        _ root: MarkdownDocBlock, _ map: MarkdownBlockMap, _ metadata: MarkdownPreBlock, cache: MarkdownLinkCache
    ) -> BlockResult {
        var stack: [Step] = [.enter(root, map, metadata)]
        var values: [BlockResult] = []
        var items: [Branch] = []
        func publish(_ result: BlockResult, _ prior: MarkdownPreBlock) {
            let key = MarkdownLinkCache.Key(content: prior.digest, policy: id)
            cache.blocks.insert(key, value: result, bytes: result.bytes)
            values.append(result)
        }
        while let step = stack.popLast() {
            switch step {
            case let .enter(block, map, pre):
                switch (block, map) {
                case (.rule, _), (_, .none):
                    values.append(BlockResult(plan: .init()))
                    continue
                case (.code, _), (.mermaid, _), (.diff, _), (.image, _), (_, .deepTail):
                    values.append(BlockResult(plan: .init(count: 1)))
                    continue
                default: break
                }
                let key = MarkdownLinkCache.Key(content: pre.digest, policy: id)
                if let hit = cache.blocks.get(key) { values.append(hit); continue }
                switch (block, map) {
                case let (.para(inline), .inline), let (.heading(_, inline), .inline):
                    guard let linked = link(inline) else {
                        publish(BlockResult(plan: .init(count: 1)), pre)
                        continue
                    }
                    let updated: MarkdownDocBlock
                    if case let .heading(level, _) = block { updated = .heading(level: level, linked.inline) }
                    else { updated = .para(linked.inline) }
                    let next = MarkdownMemoMeta.precomputeBlock(updated, map: map)
                    var plan = Plan()
                    plan.append(linked.edits)
                    publish(BlockResult(replacement: (updated, next), plan: plan), pre)
                case let (.table(value), .table):
                    publish(table(value, pre.table, cache: cache), pre)
                case let (.quote(children), .quote(maps)):
                    stack.append(.quote(children, pre))
                    for i in children.indices.reversed() {
                        stack.append(.enter(children[i], maps[i], pre.inner[i]))
                    }
                case let (.list(start, groups), .list(maps)):
                    stack.append(.list(start, groups, pre))
                    for i in groups.indices.reversed() {
                        let children = groups[i]
                        let item = pre.items[i]
                        stack.append(.item(children, item))
                        for j in children.indices.reversed() {
                            stack.append(.enter(children[j], maps[i][j], item.inner[j]))
                        }
                    }
                default: values.append(BlockResult(plan: .init(count: 1)))
                }
            case let .quote(children, pre):
                let merged = Branch(children, pre.inner, &values)
                let change = merged.changed ? (MarkdownDocBlock.quote(merged.blocks), MarkdownMemoMeta.rebuildQuoteMeta(merged.meta)) : nil
                publish(BlockResult(replacement: change, plan: merged.plan), pre)
            case let .item(children, pre):
                items.append(Branch(children, pre.inner, &values))
            case let .list(start, original, pre):
                var groups = original
                var metadata = pre.items
                var plan = Plan()
                var changed = false
                let begin = items.count - original.count
                for i in groups.indices {
                    let item = items[begin + i]
                    if item.changed {
                        groups[i] = item.blocks
                        metadata[i] = MarkdownMemoMeta.rebuildItemMeta(item.meta)
                        changed = true
                    }
                    plan.append(item.plan)
                }
                items.removeSubrange(begin...)
                var result = BlockResult(plan: plan)
                if changed {
                    result.replacement = (.list(start: start, items: groups), MarkdownMemoMeta.rebuildListMeta(start: start, items: metadata))
                }
                publish(result, pre)
            }
        }
        return values[0]
    }
}
