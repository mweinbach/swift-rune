#if os(WASI)
import Foundation
import Rune
import RuneEmbed

// One reactor owns one app. The caller writes a UTF-8 request to this scratch
// buffer, then reads the result before its next call. No Swift pointer escapes
// from a withUnsafeBytes closure and borrowed memory never crosses an event.
@MainActor
enum Bridge {
    static var canvasID: String?
    static var options = EmbedOptions()
    static var host: EmbedHandle?
    static var buffer: UnsafeMutableRawPointer?
    static var capacity = 0

    struct Mount: Decodable {
        let id: String
        let width: Float?
        let height: Float?
        let transparent: Bool?
        let fit_content_height: Bool?
    }

    static func read(_ length: Int) throws -> String {
        guard let buffer, length >= 0, length <= capacity,
              let input = String(bytes: UnsafeRawBufferPointer(start: buffer, count: length), encoding: .utf8)
        else { throw PatchError.invalidJSON("invalid UTF-8 request") }
        return input
    }

    static func write(_ result: String) -> Int {
        let bytes = Data(result.utf8)
        guard let target = runeEmbedBuffer(bytes.count) else { return 0 }
        bytes.copyBytes(to: target.assumingMemoryBound(to: UInt8.self), count: bytes.count)
        return bytes.count
    }
}

@MainActor @_cdecl("rune_embed_buffer")
func runeEmbedBuffer(_ count: Int) -> UnsafeMutableRawPointer? {
    guard count >= 0 else { return nil }
    if count > Bridge.capacity {
        Bridge.buffer?.deallocate()
        Bridge.buffer = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 8)
        Bridge.capacity = count
    }
    return Bridge.buffer
}

@MainActor @_cdecl("rune_embed_configure")
func runeEmbedConfigure(_ length: Int) -> Int {
    do {
        guard Bridge.host == nil else { throw PatchError.invalidJSON("reactor already mounted") }
        let raw = try Bridge.read(length)
        let args = try JSONDecoder().decode(Bridge.Mount.self, from: Data(raw.utf8))
        try IslandRegistry.validateCanvasId(args.id)
        var options = EmbedOptions()
        if let width = args.width, let height = args.height { options.size = Vec2(width, height) }
        options.transparent = args.transparent ?? false
        options.fitContentHeight = args.fit_content_height ?? false
        Bridge.canvasID = args.id
        Bridge.options = options
        return 1
    } catch { return -Bridge.write("invalid mount options JSON: \(error)") }
}

// Positive means accepted, zero means unmounted, a negative result is the
// length of a UTF-8 error message returned in the same buffer.
@MainActor @_cdecl("rune_embed_dispatch")
func runeEmbedDispatch(_ length: Int, _ kind: Int32) -> Int {
    guard let host = Bridge.host, host.isMounted else { return 0 }
    do {
        let input = try Bridge.read(length)
        let command: HostCommand
        switch kind {
        case 1: command = .replaceTree(tree: try parseTreeJSON(input))
        case 2: command = .patch(ops: try parsePatchJSON(input).ops)
        case 3: command = .wantRects(ids: try JSONDecoder().decode([NodeID].self, from: Data(input.utf8)))
        default: command = try parseCommandJSON(input)
        }
        return host.dispatch(command) ? 1 : 0
    } catch { return -Bridge.write(String(describing: error)) }
}

@MainActor @_cdecl("rune_embed_drain")
func runeEmbedDrain() -> Int {
    do { return Bridge.write(try encodeEventsJSON(Bridge.host?.drainEvents() ?? [])) }
    catch { return -Bridge.write(String(describing: error)) }
}

@MainActor @_cdecl("rune_embed_dropped")
func runeEmbedDropped() -> UInt64 { Bridge.host?.droppedEvents ?? 0 }

@MainActor @_cdecl("rune_embed_mounted")
func runeEmbedMounted() -> Int32 { Bridge.host?.isMounted == true ? 1 : 0 }
#endif
