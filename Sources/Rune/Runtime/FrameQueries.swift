extension Runtime {
    /// A channel recorder or a scene trace may be active independently.
    public func tracing() -> Bool { traceChannels != nil || scene.isTracing }

    /// The same named channel kinds accepted by Tx.traceChannel.
    public func traceChannel(_ name: String, kind: String, value: Float) {
        guard let parsed = TraceChannels.Kind(rawValue: kind) else { return }
        traceChannel(name, kind: parsed, value: value)
    }

    public func traceChannel(_ name: String, _ kind: String, _ value: Float) {
        traceChannel(name, kind: kind, value: value)
    }

    /// An unconsumed patch needs a rebuild even when the last scene is still.
    internal var patchPending: Bool { hotPatchSession?.pending == true }

    /// Profile in mounted tree order. A loop below a clip can have a track
    /// without contributing any draws to the submitted frame.
    internal func fpLoops() -> [String] {
        guard !loopRuntime.tracks.isEmpty else { return [] }
        let visible = paintCommands.flatMap { $0.serial == cyclePaint.serial ? Set($0.visibleLoops) : nil }
        return flatNodes.compactMap { node in
            let id = node.nodeId
            guard node.el.loopingSpec != nil, let track = loopRuntime.tracks[id],
                  !track.heldStill(at: scene.store.nodeTime(id), reducedMotion: reducedMotion),
                  visible?.contains(id) ?? (kitHooks.unseenPresence.frameById[id]?.inView == true) else {
                return nil
            }
            return node.path
        }
    }
}
