/// Keep room for modest growth. A single walk must not force repeated
/// resizing, so automatic release waits for at least 2x unused capacity.
enum AccessibilityBufferTrim {
    static let floor = 512

    static func oversized(_ capacity: Int, _ count: Int) -> Bool {
        capacity > floor && count <= (capacity - 1) / 2
    }

    private static func target(_ count: Int, floor: Int) -> Int {
        max(floor, count + count / 4)
    }

    static func array<Element>(_ collection: inout [Element], floor: Int) {
        let requested = target(collection.count, floor: floor)
        guard collection.capacity > requested else { return }
        if collection.isEmpty {
            collection = []
            return
        }
        var compact: [Element] = []
        compact.reserveCapacity(requested)
        guard compact.capacity < collection.capacity else { return }
        compact.append(contentsOf: collection)
        collection = compact
    }

    static func dictionary<Key: Hashable, Value>(_ collection: inout [Key: Value], floor: Int) {
        let requested = target(collection.count, floor: floor)
        guard collection.capacity > requested else { return }
        if collection.isEmpty {
            collection = [:]
            return
        }
        // A Swift dictionary rounds up to its own bucket size. Avoid
        // copying entries when the smaller request still lands in that bucket.
        var compact = Dictionary<Key, Value>(minimumCapacity: requested)
        guard compact.capacity < collection.capacity else { return }
        for (key, value) in collection { compact.updateValue(value, forKey: key) }
        collection = compact
    }
}
