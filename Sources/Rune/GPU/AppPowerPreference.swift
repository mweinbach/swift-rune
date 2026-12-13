/// Changes process-wide adapter selection. Already running windows retain
/// their devices. A changed preference invalidates stale startup work.
@discardableResult
public func setGpuPowerPreference(_ preference: GpuPowerPreference) -> Bool {
    GpuPower.update(preference, store: GpuPower.store, invalidate: invalidatePrewarmForPolicy)
}

public func currentGpuPowerPreference() -> GpuPowerPreference { GpuPower.current() }

public extension App {
    func gpuPowerPreference(_ preference: GpuPowerPreference) -> Self {
        setGpuPowerPreference(preference)
        return self
    }
}
