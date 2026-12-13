// Native passes shared by Lab, Cursed Settings and Site Scenes.
#if canImport(Metal)
import Metal
#endif
import Rune
import RuneFX
import RuneLight

package enum DemoDrawError: Error {
    case unbalancedLayers, missingTarget, lighting, shader(String)
}

package enum DemoPlane: Int { case scene, base, text, run, spare, output }
package enum DemoCombine: Int { case over, erase, normalize, copy, lit, resolve }

/// Native backends implement the same graph. The scratch plane changes roles
/// after each merge so no pass ever samples its own color attachment.
package protocol DemoPasses {
    func paint(_ commands: ScaledPaint, range: Range<Int>, to dst: DemoPlane, load: ScaledTargetLoad) throws
    func combine(_ op: DemoCombine, _ source: DemoPlane, _ destination: DemoPlane,
                 to target: DemoPlane, clip: SIMD4<Float>, opacity: Float) throws
    func glass(_ panes: [Glass], lights: [GlassLight], settings: GlassSettings,
               backdrop: DemoPlane, to dst: DemoPlane) throws
    func light(_ scene: LightScene, base: DemoPlane, text: DemoPlane, to dst: DemoPlane) throws
    func effects(_ layers: [FxLayer], scale: Float, clip: SIMD4<Float>, hasSource: Bool, mask: Bool,
                 blurBackdrop: Bool, before: (Int) throws -> Void) throws
}

package extension DemoPasses {
    func combine(_ op: DemoCombine, _ source: DemoPlane, _ destination: DemoPlane,
                 to target: DemoPlane, clip: SIMD4<Float>) throws {
        try combine(op, source, destination, to: target, clip: clip, opacity: 1)
    }
}

/// Recreate size-dependent targets on resize. Keep simulations and live
/// shader overrides until the host replaces the graphics device.
package final class DemoGPU {
    #if canImport(Metal)
    private var resources: DemoMetalResources?
    package var fx: FxRenderer? { resources?.fx }
    package var light: LightRenderer? { resources?.light }
    #elseif canImport(CRuneGL)
    private var resources: DemoGLResources?
    #elseif os(WASI)
    private let web = DemoWebRenderer()
    #endif

    package private(set) var rebuilt = false

    package var effectsDrawn: UInt32 {
        #if canImport(Metal) || canImport(CRuneGL)
        resources?.effectsDrawn ?? 0
        #elseif os(WASI)
        web.effectsDrawn
        #else
        0
        #endif
    }

    private let fireSimulation: Bool

    package init(fireSimulation: Bool = false) {
        self.fireSimulation = fireSimulation
    }

    package var deviceKey: DeviceKey? {
        #if canImport(Metal) || canImport(CRuneGL)
        resources?.deviceKey
        #elseif os(WASI)
        web.deviceKey
        #else
        nil
        #endif
    }

    package func release() {
        #if canImport(Metal) || canImport(CRuneGL)
        resources = nil
        #elseif os(WASI)
        web.release()
        #endif
    }

    package func draw<State>(_ frame: CompositorFrame<State>, lighting: DemoPlane?,
                             _ body: (any DemoPasses) throws -> Void) throws {
        #if canImport(Metal)
        guard let device = frame.device, let buffer = frame.commandBuffer, let output = frame.targetTexture
        else { throw DemoDrawError.missingTarget }
        let sameDevice = resources?.deviceKey == frame.deviceKey
        rebuilt = !sameDevice || resources?.format != frame.pixelFormat ||
            resources?.size.width != frame.pixelSize.width || resources?.size.height != frame.pixelSize.height
        if rebuilt {
            let previous = sameDevice ? resources : nil
            let next = try DemoMetalResources(frame, device: device, fireSimulation: fireSimulation,
                                              preserving: previous?.fx)
            next.light = previous?.light
            resources = next
        }
        guard let current = resources else { throw DemoDrawError.missingTarget }
        current.effectsDrawn = 0
        if let lighting {
            let format: MTLPixelFormat = lighting == .output ? output.pixelFormat : .rgba16Float
            let width = UInt32(output.width), height = UInt32(output.height)
            if let renderer = current.light, renderer.outputFormat == format {
                try renderer.resize(width: width, height: height)
            } else {
                current.light = try LightRenderer(device: device, width: width, height: height, outputFormat: format)
            }
        }
        try body(DemoMetalPasses(frame: frame, output: output, buffer: buffer, resources: current))
        #elseif canImport(CRuneGL)
        guard let output = frame.openGL else { throw DemoDrawError.missingTarget }
        if resources?.deviceKey != frame.deviceKey {
            resources?.abandon()
            resources = nil
        }
        rebuilt = resources?.size.width != frame.pixelSize.width || resources?.size.height != frame.pixelSize.height
        if let resources {
            if rebuilt { resources.resize(to: frame.pixelSize) }
        } else {
            resources = try DemoGLResources(frame, target: output, fireSimulation: fireSimulation)
        }
        guard let current = resources else { throw DemoDrawError.missingTarget }
        current.effectsDrawn = 0
        try body(DemoGLPasses(frame: frame, output: output, resources: current))
        #elseif os(WASI)
        try web.draw(frame, fireSimulation: fireSimulation) { try body($0) }
        rebuilt = web.rebuilt
        #else
        frame.drawUI()
        #endif
    }
}
