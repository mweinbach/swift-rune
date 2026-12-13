import RuneRef

/// Cached rasters bake the sampled texels of every descendant. A parent can
/// be admitted on a frame that omitted a resident child's instances, so it
/// must inherit the child's previously recorded pages too.
struct LayerImageDependencies {
    private struct Record {
        var signature: UInt64
        var pages: Set<Int>
    }
    private enum Content: Equatable {
        case manual(RGBA8Atlas?)
        case external
    }
    private var entries: [UInt64: Record] = [:]
    private var contents: [Int: Content] = [:]

    private static func page(_ index: Int, in frame: RenderFrame) -> Content {
        if frame.imagePages.isEmpty { return .manual(index == 0 ? frame.images : nil) }
        return .manual(frame.imagePages.indices.contains(index) ? frame.imagePages[index] : nil)
    }

    /// Runtime signatures already include individual atlas slot versions.
    /// Manually composed frames may change bytes without advancing a revision.
    func changed(in frame: RenderFrame) -> Set<Int> {
        var changed: Set<Int> = []
        for (index, previous) in contents {
            if case .external = previous {
                changed.insert(index)
            } else if previous != Self.page(index, in: frame) {
                changed.insert(index)
            }
        }
        return changed
    }

    func affected(by changed: Set<Int>?) -> [UInt64: UInt64] {
        guard changed?.isEmpty != true else { return [:] }
        var result: [UInt64: UInt64] = [:]
        for (key, entry) in entries where changed?.isDisjoint(with: entry.pages) != true {
            result[key] = entry.signature
        }
        return result
    }

    mutating func trim(retaining resident: [UInt64: UInt64]) {
        guard !entries.isEmpty else { return }
        entries = entries.filter { resident[$0.key] == $0.value.signature }
        var used: Set<Int> = []
        for entry in entries.values { used.formUnion(entry.pages) }
        contents = contents.filter { used.contains($0.key) }
    }

    /// Called only for new cache admissions. All other frames keep the
    /// resident table without another walk of the draw list.
    mutating func record(_ frame: RenderFrame, direct: Bool, resident: [UInt64: UInt64]) {
        trim(retaining: resident)
        guard !resident.isEmpty else { return }
        var stack: [(key: UInt64?, pages: Set<Int>)] = []
        for item in frame.instances {
            switch item.primitiveKind {
            case .layer:
                var key: UInt64?
                if item.params.w >= 0.5, item.params.w < 1.5,
                   let node = Self.unpack(item.radii), let signature = Self.unpack(item.uv),
                   resident[node] == signature {
                    key = node
                }
                let prior = key.flatMap { entries[$0]?.pages } ?? []
                stack.append((key, prior))
            case .layerEnd:
                guard let layer = stack.popLast(), !layer.pages.isEmpty else { continue }
                if let key = layer.key, let signature = resident[key] {
                    entries[key] = Record(signature: signature, pages: layer.pages)
                    for page in layer.pages {
                        contents[page] = direct ? .external : Self.page(page, in: frame)
                    }
                }
                if !stack.isEmpty { stack[stack.count - 1].pages.formUnion(layer.pages) }
            case .image:
                guard !stack.isEmpty else { continue }
                let value = item.params.x
                let page = value < 1 ? 0 : Int(exactly: value.rounded(.towardZero)) ?? Int.max
                stack[stack.count - 1].pages.insert(page)
            default:
                break
            }
        }
    }

    private static func unpack(_ key: SIMD4<Float>) -> UInt64? {
        guard (0...65535).contains(key.x), (0...65535).contains(key.y),
              (0...65535).contains(key.z), (0...65535).contains(key.w) else { return nil }
        return unpackU64F32(key)
    }
}
