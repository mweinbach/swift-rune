import Foundation
import Testing
@testable import Rune

/// `DropInfo::drag_id` (08dee131e) and `FileHandleProvider` mime/size requirements (bf28c3b5a).
@Suite("Upstream Sync 3355 Runtime Drag: DropInfo.dragId and provider metadata")
struct Sync3355RuntimeDragDropInfoTests {
    struct S {
        var seen: [FileDragId?] = []
    }

    @Test func dropFeedbackSeesTheActiveFileDragId() {
        let rt = Runtime(state: S(), viewport: Vec2(200, 200)) { _, _ -> El<S> in
            el().key("target").size(200, 200)
                .onDropFiles { _, _, _ in }
                .dropFeedback { (_: S, info: DropInfo) -> DropFeedback in
                    DropFeedbackLog.shared.append(info.dragId)
                    return DropFeedback.none()
                }
        }
        _ = rt.frame(at: 0)
        DropFeedbackLog.shared.reset()
        let file = DroppedFile(url: URL(fileURLWithPath: "/tmp/a.txt"))
        _ = rt.receiveFileDrop(.entered([file], at: Vec2(50, 50)), at: 0.1)
        _ = rt.receiveFileDrop(.hovered(at: Vec2(60, 60)), at: 0.2)
        let ids = DropFeedbackLog.shared.values
        #expect(ids.count >= 2)
        #expect(ids.allSatisfy { $0 != nil })
        #expect(Set(ids.compactMap { $0 }).count == 1, "one drag keeps one id across enter and hover")
        #expect(ids.first! == rt.fileDragId)
    }

    struct Custom: FileHandleProvider {
        func readData() throws -> Data { Data() }
        var mime: String? { "image/png" }
        var size: UInt64? { 42 }
    }

    struct Plain: FileHandleProvider {
        func readData() throws -> Data { Data() }
    }

    @Test func providerMetadataDispatchesThroughTheProtocol() {
        let custom: any FileHandleProvider = Custom()
        let plain: any FileHandleProvider = Plain()
        #expect(custom.mime == "image/png")
        #expect(custom.size == 42)
        #expect(plain.mime == nil)
        #expect(plain.size == nil)
    }
}

/// Lock-guarded sink so the `Sendable` feedback closure can record what it saw.
final class DropFeedbackLog: @unchecked Sendable {
    static let shared = DropFeedbackLog()
    private let lock = NSLock()
    private var items: [FileDragId?] = []
    func append(_ id: FileDragId?) { lock.lock(); items.append(id); lock.unlock() }
    func reset() { lock.lock(); items.removeAll(); lock.unlock() }
    var values: [FileDragId?] { lock.lock(); defer { lock.unlock() }; return items }
}
