/// Per-page content held by the CPU atlas at the point of a GPU residency reading.
internal struct ImagePageResidency {
    let used: UInt64
    let shown: Bool

    init(used: UInt64, shown: Bool) {
        self.used = used
        self.shown = shown
    }

    init(_ page: ImagePage) {
        used = UInt64(page.usedPixelBytes)
        shown = page.isActive && page.isShown
    }
}

extension GpuResourceUsage {
    func imageResidency(_ allocation: GpuResourceBytes, pages: [ImagePageResidency]?) -> OwnerResidency {
        var result = OwnerResidency()
        if let pages, let imagePageBytes {
            for (index, bytes) in imagePageBytes.enumerated() where bytes > 0 {
                if pages.indices.contains(index) {
                    let page = pages[index]
                    if page.shown {
                        result.addPinned(bytes, page.used)
                    } else {
                        result.addEvictable(bytes, page.used)
                    }
                } else {
                    result.addEvictable(bytes, 0)
                }
            }
            // A single transparent RGBA8 fallback is shared across missing
            // pages, separate from the indexed allocations on both backends.
            if result.allocations < allocation.count && result.allocatedBytes <= allocation.bytes,
               allocation.count - result.allocations == 1 && allocation.bytes - result.allocatedBytes == 4 {
                result.addPinned(4, 4)
            }
            if result.allocatedBytes == allocation.bytes && result.allocations == allocation.count { return result }
        }
        // Manual snapshots and interrupted uploads may lack page metadata.
        // Keep the aggregate accurate without guessing which pages are idle.
        result = OwnerResidency()
        result.addPinned(allocation.bytes, allocation.bytes, allocation.count)
        return result
    }
}
