#if os(Windows)
import Dispatch
import Foundation
import Rune
import SharedTextureArrays

private struct ArrayFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private func verify(_ result: Bool, _ message: String) throws {
    if !result { throw ArrayFailure(message) }
}

func validateSharedArrays(adapter: (high: Int32, low: UInt32)) throws {
    guard let probe = shared_probe_create(adapter.high, adapter.low) else {
        throw ArrayFailure("D3D array fixture could not find Rune's adapter")
    }
    defer { shared_probe_destroy(probe) }
    let cpu = SurfaceImporter()
    let surface = NativeSurface()
    let bridge = try D3D11FrameBridge(device: shared_probe_device(probe))
    let context = shared_probe_context(probe)

    func read(_ texture: SharedTexture, index: UInt32) throws {
        let released = DispatchSemaphore(value: 0)
        try surface.pushShared(texture.onRelease { released.signal() }, frameId: 55)
        let deadline = Date().addingTimeInterval(5)
        let revision = surface.revision
        while Date() < deadline {
            if let image = try cpu.import(surface), image.revision == revision {
                try verify(image.frameId == 55 && image.size == texture.size, "shared array size or frame ID")
                try verify(image.format == texture.format && image.color == texture.color, "shared color metadata")
                try verify(image.hdrPeakNits == (texture.color.transfer == .pq ? texture.hdrPeakNits : nil),
                           "shared HDR metadata")
                try verify(image.planes.count == (texture.format.isBiplanar ? 2 : 1), "shared plane count")
                let ext = try image.externalTexture(options: .init(colorSpace: .sourceEncoded))
                let pixel = try ext.externalTexture.load(x: 0, y: 0)
                let expected: SIMD4<Float> = texture.format.isBiplanar
                    ? SIMD4(Float(index), Float(index), Float(index), 1)
                    : index == 0 ? [0, 1, 0, 1] : [1, 0, 0, 1]
                for lane in 0..<4 {
                    try verify(abs(pixel[lane] - expected[lane]) < 0.00001,
                               "shared slice \(index) \(texture.format) expected \(expected), got \(pixel)")
                }
                try verify(released.wait(timeout: .now() + 5) == .success, "shared release callback timeout")
                try verify(released.wait(timeout: .now()) == .timedOut, "shared release callback repeated")
                return
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        throw ArrayFailure("D3D texture import timeout, \(surface.lastError ?? "unknown error")")
    }

    let targets: [(Int32, SurfacePixelFormat)] = [(87, .bgra), (10, .rgba16Float), (103, .nv12Video), (104, .p010Video)]
    for (code, format) in targets {
        for d3d12 in [false, true] {
            let raw = d3d12 ? shared_probe_d3d12(probe, code) : shared_probe_d3d11(probe, code, 1)
            guard let raw else {
                print("Adapter lacks shared \(format) texture arrays for D3D\(d3d12 ? 12 : 11)")
                continue
            }
            let submission: GPUFrame
            if d3d12 {
                submission = try GPUFrame.fromD3D12Resource(raw, arraySlice: 1)
            } else {
                submission = try GPUFrame.fromD3D11Texture(raw, arraySlice: 1)
            }
            guard case .sharedTexture(var frame) = submission.intoHandle() else {
                throw ArrayFailure("unexpected D3D texture handle")
            }
            try verify(frame.format == format && frame.arraySliceIndex == 1, "D3D producer metadata")
            if format == .p010Video {
                frame = frame.withColor(.init(matrix: .bt2020, transfer: .pq, gamut: .bt2020)).withHDRPeakNits(1200)
            }
            try read(frame, index: 1)
            try read(frame.arraySlice(0), index: 0)
            try surface.pushShared(frame.arraySlice(2), frameId: 56)
            do {
                _ = try cpu.import(surface)
                throw ArrayFailure("accepted an out-of-bounds shared slice")
            } catch is NativeSurfaceError {}
        }
        guard let producer = shared_probe_d3d11(probe, code, 0) else {
            print("Adapter lacks D3D11 decoder \(format) texture arrays")
            continue
        }
        var pending: [SharedTexture] = []
        for i in 0..<6 {
            let frame = try bridge.importSlice(context: context, source: producer, arraySlice: UInt32(i % 2))
            try verify(frame.hasProducerFence && frame.arraySliceIndex == 0, "bridge omitted its acquire fence")
            pending.append(frame)
        }
        try verify(bridge.slotCount == 4, "D3D11 bridge exceeded its reusable slot cap")
        for (i, frame) in pending.enumerated() { try read(frame, index: UInt32(i % 2)) }
        pending.removeAll()
        let cropped = try bridge.importSliceRect(context: context, source: producer, arraySlice: 1,
                                                  crop: CropRect(x: 2, width: 4, height: 4))
        try verify(cropped.size == (4, 4) && bridge.slotCount == 1, "D3D11 bridge resize")
        bridge.clear()
        try verify(bridge.slotCount == 0, "D3D11 bridge clear")
        try read(cropped, index: 1)
        do {
            _ = try bridge.importSlice(context: context, source: producer, arraySlice: 2)
            throw ArrayFailure("bridge accepted invalid array slice")
        } catch is NativeSurfaceError {}
        if format.isBiplanar {
            do {
                _ = try bridge.importSliceRect(context: context, source: producer, arraySlice: 1,
                                               crop: CropRect(x: 1, width: 4, height: 4))
                throw ArrayFailure("bridge accepted odd YUV crop origin")
            } catch is NativeSurfaceError {}
        }
    }
    for take in [true, false] {
        _ = shared_probe_d3d11(probe, 87, 1)
        guard let raw = shared_probe_handle(probe) else { throw ArrayFailure("missing shared handle") }
        let texture: SharedTexture
        if take {
            let submission = try GPUFrame.fromNTHandle(raw, width: 8, height: 4, format: .bgra)
            guard case .sharedTexture(let shared) = submission.intoHandle() else {
                throw ArrayFailure("unexpected NT texture handle")
            }
            texture = shared
        } else {
            texture = try SharedTexture.fromNTHandle(borrowing: raw, width: 8, height: 4, format: .bgra)
            shared_probe_close(raw)
        }
        try read(texture.arraySlice(1), index: 1)
    }
    surface.clear()
    cpu.clear()
    print("Verified shared D3D arrays, NT handles, bridge slots, crops, acquire waits and releases")
}
#endif
