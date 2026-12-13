import Foundation
import Testing
@testable import Rune

@Suite("Streaming image page identity and delivery")
struct LivePixelPageTests {
    private final class WakeCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func wake() { lock.withLock { count += 1 } }
    }

    @Test(arguments: [false, true])
    func sixtyUpdatesKeepTheOriginalPageAndSlot(recycle: Bool) throws {
        let length = 224 * 128 * 4
        let pixels = Pixels()
        let previous = pixels.replace(width: 224, height: 128, rgba: [UInt8](repeating: 0, count: length))
        #expect(previous.isEmpty)
        var pages = ImageAtlas()
        let first = pages.place(pixels, drawnSize: [224, 128])
        let initial = try #require(first)
        #expect(!initial.premultiplied)
        func address(_ page: ImagePage) -> UInt {
            page.data.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        }
        let start = address(pages.pages[initial.page])
        #expect(start != 0)
        var spare = [UInt8](repeating: 1, count: length)
        for n in 0..<60 {
            let byte = UInt8(n)
            if recycle {
                spare.withUnsafeMutableBufferPointer { $0.update(repeating: byte) }
                spare = pixels.replace(width: 224, height: 128, rgba: spare)
                #expect(spare.count == length)
            } else {
                pixels.set(width: 224, height: 128, rgba: [UInt8](repeating: byte, count: length))
            }
            let head = pixels.withRGBA { width, height, data in
                width == 224 && height == 128 ? data.first : nil
            }
            #expect(head == byte)
            let placement = pages.place(pixels, drawnSize: [224, 128])
            #expect(placement == initial)
            pages.endFrame()
            #expect(address(pages.pages[initial.page]) == start)
        }
        #expect(pages.pages.count == 1)
    }

    private func window(_ pixels: Pixels, shown: Bool) -> (Runtime<Void>, WakeCounter) {
        let runtime = Runtime(state: (), viewport: Vec2(8, 8), pixelScale: 1) { _, _ in
            let root: El<Void> = el().size(8, 8)
            return shown ? root.child(el().key("picture").size(4, 4).pixels(pixels)) : root
        }
        let wakes = WakeCounter()
        runtime.setLiveWaker { wakes.wake() }
        _ = runtime.renderFrame(at: 0)
        return (runtime, wakes)
    }

    private func firstRow(_ frame: RenderFrame) throws -> [UInt8] {
        let image = try #require(frame.instances.first { $0.params.y == KIND_IMAGE })
        let offset = 4 * (Int(image.uv.y) * frame.images.width + Int(image.uv.x))
        return Array(frame.images.texels[offset..<(offset + 8)])
    }

    @Test func hiddenWindowDeliversTheLatestPixelsOnlyWhenShown() throws {
        let pixels = Pixels()
        let (visible, wakes) = window(pixels, shown: true)
        let (other, idle) = window(pixels, shown: false)
        pixels.set(width: 2, height: 1, rgba: [UInt8](repeating: 255, count: 8))
        #expect(wakes.value == 1 && visible.livePending)
        #expect(idle.value == 0 && !other.livePending)
        _ = visible.renderFrame(at: 0.01)
        visible.setLiveVisible(false)
        pixels.set(width: 2, height: 1, rgba: [UInt8](repeating: 0, count: 8))
        #expect(wakes.value == 1 && !visible.livePending)
        visible.setLiveVisible(true)
        #expect(wakes.value == 2)
        let row = try firstRow(visible.renderFrame(at: 0.02))
        #expect(row == [UInt8](repeating: 0, count: 8))
        #expect(idle.value == 0)
    }

    @Test func fiftyPublicationsCoalesceIntoOneWakeAndOneUpload() throws {
        let pixels = Pixels.fromRGBA(width: 2, height: 1, rgba: [UInt8](repeating: 1, count: 8))
        let (runtime, wakes) = window(pixels, shown: true)
        var atlas = ImageAtlas()
        let first = atlas.place(pixels, drawnSize: [2, 1])
        let placement = try #require(first)
        atlas.pages[placement.page].dirty = nil
        let copies = atlas.copies
        for i in 0..<50 {
            pixels.set(width: 2, height: 1, rgba: [UInt8](repeating: UInt8(i), count: 8))
        }
        #expect(wakes.value == 1)
        let row = try firstRow(runtime.renderFrame(at: 0.01))
        #expect(row == [UInt8](repeating: 49, count: 8))
        #expect(!runtime.livePending)
        let refresh = atlas.place(pixels, drawnSize: [2, 1])
        #expect(refresh == placement)
        #expect(atlas.pages[placement.page].dirty == 0..<1)
        #expect(atlas.copies == copies + 1)
        atlas.pages[placement.page].dirty = nil
        let clean = atlas.place(pixels, drawnSize: [2, 1])
        #expect(clean == placement)
        #expect(atlas.pages[placement.page].dirty == nil)
        #expect(atlas.copies == copies + 1)
        pixels.set(width: 2, height: 1, rgba: [UInt8](repeating: 50, count: 8))
        #expect(wakes.value == 2)
    }
}
