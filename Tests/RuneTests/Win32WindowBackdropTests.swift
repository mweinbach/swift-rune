import Testing
@testable import Rune

@Suite("Windows surface and non-client backdrop policy")
struct Win32WindowBackdropTests {
    private typealias DWM = Win32SystemBackdrop
    private typealias Frame = Win32SystemBackdrop.WindowFrameFlags

    private enum Attribute: Equatable {
        case dark(Bool)
        case material(Int32)
        case frame(Int32)
    }

    private struct Attributes: Win32BackdropSeam {
        var calls: [Attribute] = []
        var materialStatus: Int32 = 0
        var frameStatus: Int32 = 0

        mutating func setSystemBackdrop(hwnd: Int, value: Int32) -> Int32 {
            calls.append(.material(value))
            return materialStatus
        }

        mutating func setImmersiveDarkMode(hwnd: Int, dark: Bool) -> Int32 {
            calls.append(.dark(dark))
            return 0
        }

        mutating func setNCRenderingPolicy(hwnd: Int, policy: Int32) -> Int32 {
            calls.append(.frame(policy))
            return frameStatus
        }
    }

    @Test(arguments: [WindowBackdrop.mica, .micaAlt, .acrylic])
    func opaqueVisualCanSwitchButOnlyPremultipliedAlphaActivates(_ material: WindowBackdrop) {
        for build: UInt32? in [nil, 0, 22000, 22620, 22621, 22631, 26100] {
            let valid = (build ?? 0) >= 22621
            for alpha: SurfaceCompositeAlphaMode? in [nil, .opaque, .inherit, .preMultiplied, .postMultiplied] {
                var input = DWM.Inputs(requested: material, build: build, transparent: false, alphaMode: alpha)
                #expect(DWM.windowsSupportedMask(input) == (valid && alpha != nil ? 7 : 0))
                #expect(DWM.eligibleBackdrop(input) == nil)
                input.transparent = true
                let supported = valid && alpha == .preMultiplied
                #expect(DWM.hostSupportsDwm(input) == supported)
                #expect(DWM.eligibleBackdrop(input) == (supported ? material : nil))
            }
        }
    }

    @Test func cpuAndHwndCannotActivateMaterials() {
        for device: DWM.GpuDeviceType? in [nil, .cpu, .other, .virtualGpu, .integratedGpu, .discreteGpu] {
            var input = DWM.Inputs(requested: .mica, deviceType: device)
            #expect(DWM.hostSupportsDwm(input) == (device != nil && device != .cpu))
            input.cpuPainter = true
            #expect(!DWM.hostSupportsDwm(input))
            input.cpuPainter = false
            input.swapchain = .dxgiFromHwnd
            #expect(!DWM.hostSupportsDwm(input))
        }
        #expect(DWM.eligibleBackdrop(.init(requested: .blur)) == nil)
    }

    @Test func ownFramesAndShadowsRetainWindowStyle() {
        let plain = Frame(borderless: true)
        #expect(plain.policy(.init(), active: .none) == .disabled)
        #expect(plain.policy(.init(transparent: false), active: .none) == .useWindowStyle)
        #expect(plain.policy(.init(cpuPainter: true), active: .none) == .useWindowStyle)
        #expect(plain.policy(.init(requested: .blur), active: .none) == .useWindowStyle)
        #expect(plain.policy(.init(), active: .mica) == .useWindowStyle)
        for frame in [Frame(), Frame(borderless: true, ownFrame: true),
                      Frame(borderless: true, undecoratedShadow: true)] {
            #expect(frame.policy(.init(), active: .none) == .useWindowStyle)
        }
    }

    @Test(arguments: [false, true])
    func attributeOrderSurvivesSwitchesForceAndDeviceLoss(overlay: Bool) {
        var attrs = Attributes()
        var tracker = DWM.BackdropTracker()
        let frame = Frame(isOverlay: overlay, borderless: true)
        func apply(_ material: WindowBackdrop, force: Bool = false, cpu: Bool = false) -> DWM.BackdropSync {
            tracker.sync(hwnd: 1, inputs: .init(requested: material, cpuPainter: cpu), frame: frame,
                         forceReapply: force, dark: true, seam: &attrs)
        }
        _ = apply(.none)
        _ = apply(.none)
        #expect(attrs.calls == [.frame(1)])
        attrs.calls.removeAll()
        #expect(apply(.mica).active == .mica)
        _ = apply(.mica)
        _ = apply(.acrylic)
        #expect(attrs.calls == [.frame(0), .dark(true), .material(2), .material(3)])
        attrs.calls.removeAll()
        _ = apply(.acrylic, force: true)
        _ = apply(.none)
        #expect(attrs.calls == [.dark(true), .material(3), .material(1), .frame(1)])
        attrs.calls.removeAll()
        _ = apply(.micaAlt)
        let lost = apply(.micaAlt, cpu: true)
        #expect(lost.active == .none)
        #expect(lost.opaqueFallback == !overlay)
        #expect(attrs.calls == [.frame(0), .dark(true), .material(4), .material(1)])
    }

    @Test func failedFrameWritesRetryOnlyOncePerSync() {
        var attrs = Attributes(frameStatus: -1)
        var tracker = DWM.BackdropTracker()
        func apply(_ material: WindowBackdrop) -> DWM.BackdropSync {
            tracker.sync(hwnd: 1, inputs: .init(requested: material), frame: Frame(borderless: true),
                         forceReapply: false, dark: false, seam: &attrs)
        }
        _ = apply(.none)
        #expect(tracker.nonClient.applied == nil)
        attrs.frameStatus = 0
        _ = apply(.none)
        #expect(attrs.calls == [.frame(1), .frame(1)])
        attrs.calls.removeAll()
        attrs.frameStatus = -1
        _ = apply(.mica)
        #expect(tracker.nonClient.applied == .disabled)
        #expect(attrs.calls == [.frame(0), .dark(false), .material(2)])
        attrs.frameStatus = 0
        attrs.materialStatus = -1
        let sync = apply(.micaAlt)
        #expect(sync.active == .none && sync.opaqueFallback)
        #expect(tracker.nonClient.applied == .useWindowStyle)
        #expect(tracker.applied == .cleared)
        #expect(Array(attrs.calls.suffix(3)) == [.frame(0), .material(4), .material(1)])
        attrs.materialStatus = 0
        #expect(apply(.micaAlt).active == .micaAlt)
        #expect(Array(attrs.calls.suffix(2)) == [.dark(false), .material(4)])
    }
}
