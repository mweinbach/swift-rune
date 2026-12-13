#if os(WASI)
import Foundation

@MainActor @_cdecl("rune_web_video_enable")
func runeWebVideoEnable(_ flags: UInt32) {
    let runtime = WebVideoRuntime.shared
    if flags == 0 { runtime.reset() }
    else { runtime.enable(.init(rawValue: flags)) }
}

@MainActor @_cdecl("rune_web_video_next")
func runeWebVideoNext() -> Int {
    let commands = WebVideoRuntime.shared.commands()
    guard !commands.isEmpty else { return 0 }
    do {
        let data = try JSONEncoder().encode(commands)
        guard let bytes = RuneWebReactor.reserve(data.count) else { return -1 }
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
        return data.count
    } catch { return RuneWebReactor.report(error) }
}

@MainActor @_cdecl("rune_web_video_event")
func runeWebVideoEvent(_ count: Int) -> Int {
    guard count > 0, count <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer,
          let event = try? JSONDecoder().decode(WebVideoPageEvent.self, from: Data(bytes: bytes, count: count)),
          WebVideoRuntime.shared.receive(event) else { return 0 }
    RuneWebReactor.session?.waker.wake()
    return 1
}

/// Input providers can deliberately return short reads. Keep every transfer
/// bounded independently of the media's total length.
@MainActor @_cdecl("rune_web_video_stream")
func runeWebVideoStream(_ id: UInt32, _ offset: Double, _ count: Int) -> Int {
    guard let position = UInt64(exactly: offset), count > 0, count <= 128 * 1024,
          let stream = WebVideoRuntime.shared.player(id)?.stream,
          position < stream.length, let bytes = RuneWebReactor.reserve(count) else { return -1 }
    do {
        return try stream.read(at: position, into: UnsafeMutableRawBufferPointer(start: bytes, count: count))
    } catch { return -1 }
}
#endif
