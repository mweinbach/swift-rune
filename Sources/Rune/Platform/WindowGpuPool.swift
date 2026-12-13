/// EGL and WGL keep pipeline objects with the context that created them.
/// Windows attached to the same display and adapter share a parking
/// generation. A closed window can retain its own compiled programs while
/// another window still uses that GPU. The last live window, a replacement
/// adapter or a new display ends the generation.
struct WindowGpuPool {
    final class Generation: Sendable {
        let adapter: DisplayGpuAdapter
        init(_ adapter: DisplayGpuAdapter) { self.adapter = adapter }
    }

    private(set) var current: Generation?
    private var live: [DeviceKey: GpuDeviceTracker] = [:]

    mutating func attach(_ key: DeviceKey, adapter: DisplayGpuAdapter, tracker: GpuDeviceTracker) {
        guard !tracker.isLost else { return }
        if current?.adapter != adapter || !hasLiveOwner {
            current = Generation(adapter)
            live.removeAll(keepingCapacity: true)
        }
        live[key] = tracker
    }

    mutating func detach(_ key: DeviceKey) {
        guard live.removeValue(forKey: key) != nil else { return }
        if !hasLiveOwner { invalidate() }
    }

    mutating func invalidate() {
        live.removeAll()
        current = nil
    }

    private var hasLiveOwner: Bool { live.values.contains { !$0.isLost } }

    func mayPark(_ key: DeviceKey, allow: Bool, supported: Bool, terminal: Bool) -> Generation? {
        guard allow, supported, !terminal, let device = live[key], !device.isLost,
              live.contains(where: { $0.key != key && !$0.value.isLost }) else { return nil }
        return current
    }

    func canResume(_ ticket: Generation, tracker: GpuDeviceTracker) -> Bool {
        current === ticket && !tracker.isLost && hasLiveOwner
    }
}

#if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
struct ParkedWindowRenderer {
    let renderer: PortableGLRenderer
    private let generation: WindowGpuPool.Generation

    init?(_ renderer: PortableGLRenderer, supported: Bool, terminal: Bool) {
        let key = renderer.compositorDeviceKey
        guard let generation = OpenGLWarmup.shared.park(key, supported: supported, terminal: terminal) else {
            return nil
        }
        self.renderer = renderer
        self.generation = generation
        renderer.clearForPark()
    }

    var reusable: Bool {
        OpenGLWarmup.shared.canResume(generation, tracker: renderer.gpuTracker)
    }

    func discard(current: Bool) {
        if current && !renderer.gpuTracker.isLost { renderer.close() }
        else {
            renderer.gpuTracker.markCleanDrop()
            renderer.abandon()
        }
    }
}
#endif
