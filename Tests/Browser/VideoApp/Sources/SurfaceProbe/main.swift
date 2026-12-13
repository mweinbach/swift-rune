import Rune

#if os(WASI)
import Foundation

struct SurfaceState {
    let surface: NativeSurface
    let registration: WebSurfaceHandle
}

let surface = NativeSurface()

/// Send complete BGRA planes, with a small changing patch and an intentionally
/// skipped predecessor. Exercise the public producer API inside the reactor.
@MainActor @_cdecl("rune_probe_surface_bytes")
func pushBytes(_ step: UInt32) -> Int32 {
    guard (1...4).contains(step) else { return 0 }
    var bytes = Data(repeating: 0, count: 32 * 24 * 4)
    for offset in stride(from: 0, to: bytes.count, by: 4) {
        bytes[offset + 2] = 255
        bytes[offset + 3] = 255
    }
    if step > 1 {
        for y in 9..<15 {
            for x in 13..<19 {
                let index = (y * 32 + x) * 4
                bytes[index] = step == 2 ? 0 : 255
                bytes[index + 1] = step == 2 ? 255 : 0
                bytes[index + 2] = step == 4 ? 255 : 0
            }
        }
    }
    do {
        let frame = try ByteFrame(width: 32, height: 24, format: .bgra, color: .srgb, planes: [bytes])
        let id = UInt64(step)
        if step == 1 {
            try surface.pushBytes(frame, frameId: id)
        } else {
            let patch = frame.withDirtyRects([[13, 9, 6, 6]]).withPredecessorFrameId(step == 4 ? 1 : id - 1)
            try surface.pushDirtyBytes(patch, frameId: id)
        }
        return 1
    } catch {
        print(error)
        return 0
    }
}
let handle = try registerSurface("probe", surface)
let spec = AppSpec<SurfaceState>(
    title: "External surfaces", size: Vec2(32, 24),
    state: SurfaceState(surface: surface, registration: handle),
    setupState: { state, waker in state.surface.setWaker { waker.wake() } }
) { state, _ in
    el().sizeFull().bg(.black).nativeSurface(state.surface, .stretch)
}
try RuneApp.run(spec)
#else
print("Build rune-surface-probe for WASI and open the surface-wasi browser fixture.")
#endif
