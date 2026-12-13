import Foundation
#if canImport(Darwin)
import os
#else
import Synchronization
#endif

/// One allocation owns all mip views of a budgeted image. GL names retire
/// through their owning context. WebGPU objects stay in the creating JS
/// realm, so only Sendable view handles may cross a Swift worker boundary.
final class ManagedHeadTexture: GpuHeadControl, Sendable {
    private struct Slot: Sendable { weak var value: GpuResidentSlot? }
    private let deviceKey: UInt64
    private let slot: Slot
    #if canImport(Darwin)
    private let resources: OSAllocatedUnfairLock<[any Sendable]>
    #else
    private let resources: Mutex<[any Sendable]>
    #endif
    let supportsPurgeable: Bool

    init(views: [any Sendable], slot: GpuResidentSlot?, deviceKey: UInt64) {
        #if canImport(Darwin)
        resources = OSAllocatedUnfairLock(initialState: views)
        #else
        resources = Mutex(views)
        #endif
        self.deviceKey = deviceKey
        self.slot = Slot(value: slot)
        #if canImport(Metal)
        self.supportsPurgeable = views.first is MetalImageTexture
        #else
        self.supportsPurgeable = false
        #endif
    }

    var isLive: Bool { resources.withLock { !$0.isEmpty } }
    var views: [any Sendable] { resources.withLock { $0 } }

    private func changeStateLocked(_ state: PurgeableState, views: [any Sendable]) -> PurgeableState? {
        #if canImport(Metal)
        if let texture = views.first as? MetalImageTexture {
            return setTexturePurgeable(texture.storage, state)
        }
        #endif
        return nil
    }

    func setVolatile() -> Bool {
        guard supportsPurgeable else { return false }
        return resources.withLock { changeStateLocked(.volatile, views: $0) != nil }
    }

    func makeNonVolatile() -> Bool {
        let (intact, retired): (Bool, [any Sendable]) = resources.withLock { views in
            guard !views.isEmpty else { return (false, []) }
            guard supportsPurgeable else { return (true, []) }
            guard let previous = changeStateLocked(.nonVolatile, views: views) else { return (false, []) }
            guard previous == .empty else { return (true, []) }
            defer { views = [] }
            return (false, views)
        }
        if !retired.isEmpty { evictOwnSlot() }
        return intact
    }

    func purgeEmptyForTest() -> Bool {
        guard supportsPurgeable else { return false }
        return resources.withLock { changeStateLocked(.empty, views: $0) != nil }
    }

    private func evictOwnSlot() {
        // A later decode may already have replaced the same device's slot.
        slot.value?.evictDevice(deviceKey, matching: { ($0 as? UploadedImageTexture)?.budgetHead === self })
    }

    func release() {
        let retired: [any Sendable] = resources.withLock { views in
            guard !views.isEmpty else { return [] }
            if supportsPurgeable { _ = changeStateLocked(.empty, views: views) }
            defer { views = [] }
            return views
        }
        // Device handles and GL texture owners can invoke other locks in deinit.
        if !retired.isEmpty { evictOwnSlot() }
    }
}
