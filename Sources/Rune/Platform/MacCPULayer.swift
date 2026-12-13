#if os(macOS)
import AppKit
import QuartzCore
import CoreGraphics

/// Owns only the CPU image layer. Other sublayers (native views, overlays)
/// stay attached and keep their independent animation transactions.
@MainActor
final class MacCPULayer: MacCPUFrameSink {
    private let root: CALayer
    private let colorSpace: CGColorSpace
    let layer = CALayer()

    init(root: CALayer, alpha: Bool, scale: Double, colorSpace: MacColorSpace, anchor: ResizeAnchor) {
        self.root = root
        switch colorSpace {
        case .srgb: self.colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        case .unmanaged: self.colorSpace = CGColorSpaceCreateDeviceRGB()
        }
        update {
            MacOSMetalLayerSurface.disableImplicitAnimations(on: layer)
            layer.isOpaque = !alpha
            layer.needsDisplayOnBoundsChange = false
            layer.frame = root.bounds
            root.addSublayer(layer)
            applyAnchor(anchor)
            layer.contentsScale = CGFloat(MacCPUFrameLayout.validScale(scale) ?? 1)
        }
    }

    private func update(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }

    private func applyAnchor(_ anchor: ResizeAnchor) {
        layer.contentsGravity = MacOSMetalLayerSurface.contentsGravity(
            for: anchor, geometryFlipped: layer.contentsAreFlipped())
    }

    func setScale(_ value: Double) {
        update { layer.contentsScale = CGFloat(value) }
    }

    func setAnchor(_ anchor: ResizeAnchor) {
        update { applyAnchor(anchor) }
    }

    func present(_ upload: MacCPUUpload) -> Bool {
        let target = upload.target
        guard let provider = CGDataProvider(data: Data(target.pixels) as CFData),
              let image = CGImage(width: target.width, height: target.height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: target.stride, space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: upload.bitmapInfo), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return false }
        update {
            if layer.frame != root.bounds { layer.frame = root.bounds }
            if layer.contentsScale != CGFloat(upload.scale) { layer.contentsScale = CGFloat(upload.scale) }
            if layer.isOpaque == upload.alpha { layer.isOpaque = !upload.alpha }
            layer.contents = image
        }
        return true
    }

    func teardown() {
        update {
            layer.contents = nil
            layer.removeFromSuperlayer()
        }
    }
}
#endif
