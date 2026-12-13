extension AnimationStore {
    /// Early-exit queries for readers that only need to know if a class
    /// of property is moving. Avoid allocating one tuple per track.
    package func containsActiveProperty(_ matches: (PropId) -> Bool) -> Bool {
        for index in activeIndices where matches(tMeta[Int(index)].prop) { return true }
        return false
    }

    package func containsTouchedProperty(_ matches: (PropId) -> Bool) -> Bool {
        for id in touchedBuffer where contains(id) && matches(tMeta[id.indexInt].prop) { return true }
        return false
    }
}
