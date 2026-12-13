import Foundation
import RuneMotion
import RuneRef

/// Pure geometry and raster policy shared by the UIKit delegate and headless checks.
enum IOSLargeContent {
    struct CacheKey: Equatable {
        let node: NodeId
        let title: TextUTF8Key?
        let icon: IconCacheKey?
        let pixels: Int

        init(_ item: LargeContentItem, scale: Float) {
            node = item.nodeID
            title = item.title.map { TextUTF8Key($0) }
            icon = item.icon?.cacheKey
            pixels = rasterSize(scale).pixels
        }
    }

    static func rasterSize(_ scale: Float) -> (pixels: Int, scale: Float) {
        let safe = scale.isFinite && scale > 0 ? min(3, max(1, scale)) : 1
        return (max(24, min(256, Int((72 * safe).rounded()))), safe)
    }

    static func point(_ x: Float, _ y: Float) -> Vec2? {
        x.isFinite && y.isFinite ? Vec2(x, y) : nil
    }

    static func resolve(enabled: Bool, hit: @autoclosure () -> LargeContentItem?) -> LargeContentItem? {
        guard enabled, let item = hit(), !item.spec.isEmpty else { return nil }
        return item
    }

    static func iconPNG(_ icon: IconSource, scale: Float) -> (data: Data, pixels: Int, scale: Float)? {
        let (px, cleanScale) = rasterSize(scale)
        let mask = iconCoverage(icon, pixelSize: px)
        guard mask.count == px * px, mask.contains(where: { $0 != 0 }) else { return nil }
        var rgba = [UInt8](repeating: 255, count: mask.count * 4)
        for i in mask.indices { rgba[i * 4 + 3] = mask[i] }
        guard let data = try? Frame(width: px, height: px, rgba: rgba).pngData() else { return nil }
        return (data, px, cleanScale)
    }
}

#if os(iOS) && canImport(UIKit)
import UIKit

/// UIKit retains items across the gesture. Metadata is immutable and has no
/// reference to the view, the runtime or a handler from an earlier commit.
@MainActor
private final class IOSLargeContentItem: NSObject, UILargeContentViewerItem {
    let node: NodeId
    let largeContentTitle: String?
    let largeContentImage: UIImage?
    let showsLargeContentViewer = true
    let scalesLargeContentImage = true
    let largeContentImageInsets = UIEdgeInsets.zero

    init(_ item: LargeContentItem, scale: Float) {
        node = item.nodeID
        largeContentTitle = item.title
        if let icon = item.icon, let png = IOSLargeContent.iconPNG(icon, scale: scale) {
            largeContentImage = UIImage(data: png.data, scale: CGFloat(png.scale))?.withRenderingMode(.alwaysTemplate)
        } else {
            largeContentImage = nil
        }
        super.init()
    }
}

@MainActor
final class IOSLargeContentViewer: NSObject, UILargeContentViewerInteractionDelegate {
    private var interaction: UILargeContentViewerInteraction?
    private var cached: (key: IOSLargeContent.CacheKey, item: IOSLargeContentItem)?
    private let query: (Vec2) -> LargeContentItem?
    private let activate: (NodeId, Vec2) -> Void

    init(view: UIView, query: @escaping (Vec2) -> LargeContentItem?,
         activate: @escaping (NodeId, Vec2) -> Void) {
        self.query = query
        self.activate = activate
        super.init()
        let interaction = UILargeContentViewerInteraction(delegate: self)
        self.interaction = interaction
        view.addInteraction(interaction)
    }

    func detach() {
        let previous = interaction
        interaction = nil
        cached = nil
        if let previous { previous.view?.removeInteraction(previous) }
    }

    func largeContentViewerInteraction(_ interaction: UILargeContentViewerInteraction,
                                      itemAt point: CGPoint) -> (any UILargeContentViewerItem)? {
        guard self.interaction === interaction, let view = interaction.view,
              let p = IOSLargeContent.point(Float(point.x), Float(point.y)),
              let item = IOSLargeContent.resolve(enabled: UILargeContentViewerInteraction.isEnabled, hit: query(p)),
              self.interaction === interaction else {
            cached = nil
            return nil
        }
        let scale = Float(view.window?.screen.scale ?? view.contentScaleFactor)
        let key = IOSLargeContent.CacheKey(item, scale: scale)
        if let cached, cached.key == key { return cached.item }
        let resolved = IOSLargeContentItem(item, scale: scale)
        cached = (key, resolved)
        return resolved
    }

    func largeContentViewerInteraction(_ interaction: UILargeContentViewerInteraction,
                                      didEndOn item: (any UILargeContentViewerItem)?, at point: CGPoint) {
        cached = nil
        guard self.interaction === interaction, let item = item as? IOSLargeContentItem else { return }
        activate(item.node, Vec2(Float(point.x), Float(point.y)))
    }
}
#endif
