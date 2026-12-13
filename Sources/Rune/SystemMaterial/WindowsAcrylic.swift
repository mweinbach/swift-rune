#if os(Windows)
import CRuneWin32
import Foundation

/// Probe and compile with the same WinRT implementation used for live
/// brushes. A test or capability check does not require an HWND.
struct NativeAcrylicFactory: AcrylicFactorySeam {
    static let availability: WindowsHostAvailability = {
        var factory = Self()
        return probeWindowsHost(seam: &factory)
    }()

    static func error(_ status: Int32) -> WindowsMaterialError {
        WindowsMaterialError("HRESULT 0x" + String(UInt32(bitPattern: status), radix: 16))
    }

    func windowsBuild() -> UInt32? {
        let build = rune_win_os_build()
        return build != 0 ? build : nil
    }

    func dwmCompositionEnabled() -> Result<Bool, WindowsMaterialError> {
        var enabled: Int32 = 0
        let status = rune_win_material_composed(&enabled)
        return status < 0 ? .failure(Self.error(status)) : .success(enabled != 0)
    }

    func ensureDispatcherQueue() -> Result<Void, WindowsMaterialError> {
        let status = rune_win_material_dispatcher()
        return status < 0 ? .failure(Self.error(status)) : .success(())
    }

    func createCompositor() -> Result<OpaquePointer, WindowsMaterialError> {
        var target: OpaquePointer?
        let status = rune_win_material_compositor(&target)
        if status >= 0, let target { return .success(target) }
        return .failure(Self.error(status))
    }

    func createHostBackdropBrush(compositor: OpaquePointer) -> Result<OpaquePointer, WindowsMaterialError> {
        let status = rune_win_material_backdrop(compositor)
        // The target keeps its own reference to the backdrop. The handle
        // names the owning target and stays local to this apartment.
        return status < 0 ? .failure(Self.error(status)) : .success(compositor)
    }

    func createAcrylicBrush(compositor: OpaquePointer, backdrop: OpaquePointer,
                            recipe: AcrylicRecipe) -> Result<OpaquePointer, WindowsMaterialError> {
        guard compositor == backdrop else { return .failure("Backdrop belongs to another compositor") }
        return Self.compile(compositor, recipe: recipe)
    }

    func closeBackdropBrush(_ brush: OpaquePointer) { rune_win_material_release_backdrop(brush) }
    func closeEffectBrush(_ brush: OpaquePointer) { rune_win_material_release_brush(brush) }
    func closeCompositor(_ owner: OpaquePointer) { rune_win_material_destroy(owner) }

    static func compile(_ target: OpaquePointer, recipe: AcrylicRecipe) -> Result<OpaquePointer, WindowsMaterialError> {
        let graph = recipe.graphDesc()
        var brush: OpaquePointer?
        let l = graph.luminosityColor
        let t = graph.tintColor
        let status = (graph.saturationMatrix ?? []).withUnsafeBufferPointer { matrix in
            rune_win_material_brush(target, matrix.count == 20 ? matrix.baseAddress : nil,
                                    [l.x, l.y, l.z, l.w], [t.x, t.y, t.z, t.w], &brush)
        }
        if status >= 0, let brush { return .success(brush) }
        return .failure(Self.error(status))
    }
}

/// WinRT objects and the handover surface live on the HWND's apartment.
/// Each material controller owns its target and its compiled brush cache.
private final class NativeWindowsMaterials: WindowsMaterialSeam {
    let window: OpaquePointer
    private var target: OpaquePointer?
    private var policyWatch: OpaquePointer?
    private var cache = AcrylicBrushCache<OpaquePointer>()
    private var applied: [Int: AcrylicBrushKey] = [:]

    init(window: OpaquePointer) { self.window = window }
    deinit {
        stopWatching()
        destroyTarget()
    }

    func policyBits() -> Int32 {
        if policyWatch == nil { policyWatch = rune_win_material_watch(rune_win_hwnd(window)) }
        return rune_win_material_policy(policyWatch)
    }

    func stopWatching() {
        if let policyWatch {
            rune_win_material_unwatch(policyWatch)
            self.policyWatch = nil
        }
    }

    private func result(_ code: Int32) -> Result<Void, WindowsMaterialError> {
        code < 0 ? .failure(NativeAcrylicFactory.error(code)) : .success(())
    }

    func probeHost() -> WindowsHostAvailability { NativeAcrylicFactory.availability }

    func setHandoverTopmost(hwnd: Int, topmost: Bool) -> Result<Void, WindowsMaterialError> {
        result(rune_win_material_topmost(window, topmost ? 1 : 0))
    }

    func setHostBackdropBrush(hwnd: Int, enabled: Bool) -> Result<Void, WindowsMaterialError> {
        result(rune_win_material_enable(UnsafeMutableRawPointer(bitPattern: hwnd), enabled ? 1 : 0))
    }

    func createTarget(hwnd: Int) -> Result<Void, WindowsMaterialError> {
        result(rune_win_material_create(UnsafeMutableRawPointer(bitPattern: hwnd), &target))
    }

    func destroyTarget() {
        guard let target else { return }
        rune_win_material_detach_brushes(target)
        applied.removeAll()
        cache.clear { rune_win_material_release_brush($0) }
        cache = AcrylicBrushCache()
        rune_win_material_destroy(target)
        self.target = nil
    }

    func createVisual(slotId: Int) -> Result<Void, WindowsMaterialError> {
        result(rune_win_material_insert(target, Int32(clamping: slotId)))
    }

    private func compile(_ key: AcrylicBrushKey) -> Result<OpaquePointer, WindowsMaterialError> {
        guard let target else { return .failure("Acrylic target unavailable") }
        return NativeAcrylicFactory.compile(target, recipe: .fromKey(key))
    }

    private func acrylic(_ key: AcrylicBrushKey) -> OpaquePointer? {
        let value = cache.getOrCreate(key: key, create: compile, close: { [self] brush in
            // A factory failure retires the entire graph family. Unbind it
            // from all visuals before closing the first compiled brush.
            if !applied.isEmpty {
                rune_win_material_detach_brushes(target)
                applied.removeAll()
            }
            rune_win_material_release_brush(brush)
        })
        switch value {
        case .success(let brush): return brush
        case .failure(let error):
            RuneStandardIO.error("rune: Windows Acrylic factory unavailable, using flat tint (\(error))\n")
            return nil
        }
    }

    func updateVisual(slotId: Int, spec: WindowsVisualSpec) -> Result<Void, WindowsMaterialError> {
        let key = AcrylicRecipe.resolve(material: spec.material, dark: spec.dark, params: spec.params).cacheKey()
        let brush = spec.tintMode == .acrylic ? acrylic(key) : nil
        let choice = resolveAcrylicBrushChoice(mode: spec.tintMode, material: spec.material, params: spec.params,
                                              dark: spec.dark, acrylicAvailable: brush != nil)
        var flat: UInt32 = 0
        if case .flatTint(let argb) = choice {
            flat = argb.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        let status = rune_win_material_update(target, Int32(clamping: slotId), spec.offset.x, spec.offset.y,
            spec.size.x, spec.size.y, spec.radius, spec.opacity, spec.clip == .geometric ? 1 : 0, brush, flat)
        guard status >= 0 else { return .failure(NativeAcrylicFactory.error(status)) }
        applied[slotId] = brush == nil ? nil : key
        cache.evictUnused(inUse: { applied.values.contains($0) }, close: { rune_win_material_release_brush($0) })
        return .success(())
    }

    func hideVisual(slotId: Int) -> Result<Void, WindowsMaterialError> {
        result(rune_win_material_hide(target, Int32(clamping: slotId)))
    }

    func removeVisual(slotId: Int) {
        rune_win_material_remove(target, Int32(clamping: slotId))
        applied.removeValue(forKey: slotId)
    }

    func commit() -> Result<Void, WindowsMaterialError> { result(rune_win_material_commit(target)) }
}

@MainActor
final class WindowsAcrylic {
    private let controller: WindowsMaterialController
    private var native: NativeWindowsMaterials
    private var cachedPolicy: WindowsEffectsPolicy?
    private var epoch: UInt64 = 0

    init(window: OpaquePointer) {
        native = NativeWindowsMaterials(window: window)
        let env = ProcessInfo.processInfo.environment
        controller = WindowsMaterialController(mode: .launchMode,
            clip: .parse(env["RUNE_WIN_MATERIAL_CLIP"]), tint: .parse(env["RUNE_WIN_MATERIAL_TINT"]))
    }

    private func effects() -> WindowsEffectsPolicy {
        if let cachedPolicy { return cachedPolicy }
        let bits = native.policyBits()
        let saver = rune_win_material_saver(native.window) != 0
        let policy = WindowsEffectsPolicy(
            advancedEffects: bits & 1 != 0,
            energySaver: bits & 2 != 0 || saver,
            compositionEffects: bits & 4 != 0,
            highContrast: bits & 8 != 0,
            remoteSession: bits & 16 != 0
        )
        cachedPolicy = policy
        return policy
    }

    func settingsChanged() -> Bool {
        guard let old = cachedPolicy else { return false }
        cachedPolicy = nil
        let new = effects()
        guard new != old else { return false }
        return controller.onPolicyChanged(new, seam: &native)
    }

    func update<State>(_ runtime: Runtime<State>, frame: RenderFrame,
                       topmost: Bool, gpu: Bool) -> Bool {
        let found = frame.materials.contains(where: \.windowsBackdrop)
        guard found || controller.isNative || runtime.windowsAcrylicMaterials else { return false }
        let window = native.window
        let newEpoch = rune_win_dxgi_epoch(window)
        if epoch != newEpoch {
            if epoch != 0 { controller.onDeviceLoss(seam: &native) }
            epoch = newEpoch
        }
        let hasVisual = gpu && rune_win_material_available(window) != 0
        var policy = effects()
        policy.highContrast = policy.highContrast || runtime.systemContrast() != nil
        let inputs = WindowsMaterialInputs(
            transparent: runtime.windowEffects.transparent, build: rune_win_os_build(),
            swapchain: hasVisual ? .dxgiFromVisual : .dxgiFromHwnd,
            alphaMode: hasVisual ? .preMultiplied : nil, cpuPainter: !gpu,
            rendererKind: runtime.rendererKind(), deviceType: hasVisual ? .other : nil,
            windowBackdrop: runtime.windowBackdrop(), mode: controller.mode, hasHandover: hasVisual,
            compositionTopmost: topmost, hasNativeViews: !runtime.nativeViews().isEmpty, effects: policy)
        let rebuild = controller.update(hwnd: Int(bitPattern: rune_win_hwnd(window)), inputs: inputs,
                                        found: found, seam: &native)
        let was = runtime.windowsAcrylicMaterials
        runtime.windowsAcrylicMaterials = controller.isNative
        return rebuild || (found && was != controller.isNative)
    }

    func present(_ frame: RenderFrame, dark: Bool) -> Bool {
        guard controller.isNative else { return true }
        return controller.present(draws: frame.materials.filter(\.windowsBackdrop), dark: dark,
                                  seam: &native, present: {})
    }

    func teardown<State>(_ runtime: Runtime<State>, lost: Bool = false) {
        if lost { controller.onDeviceLoss(seam: &native) }
        else { controller.teardown(seam: &native) }
        native.stopWatching()
        cachedPolicy = nil
        runtime.windowsAcrylicMaterials = false
        epoch = 0
    }
}
#endif
